import Foundation

/// What a tar header describes, after pax overrides.
struct TarEntry: Equatable {
    enum Kind: Equatable { case file, directory, skipped }
    let path: String
    let kind: Kind
    let size: Int
}

protocol TarSink: AnyObject {
    /// Called for every file, directory and skipped (link, device, fifo) entry. A file's bytes follow through `write`.
    func begin(_ entry: TarEntry) throws
    func write(_ bytes: ArraySlice<UInt8>) throws
    func end() throws
    /// The `comment` record of a global pax header (git puts the commit id there).
    func globalComment(_ comment: String)
}

/// Incremental ustar / pax reader. Feed it decompressed bytes in any chunking; `finish` checks nothing was cut short.
final class TarReader {
    private enum State {
        case header
        case body(remaining: Int, padding: Int, role: Role)
        case padding(Int)
        case done
    }
    private enum Role { case file, skip, pax, globalPax }

    private let sink: TarSink
    private let maxEntries: Int
    private var buffer = [UInt8]()
    private var position = 0
    private var state = State.header
    private var entries = 0
    private var paxPath: String?
    private var paxSize: Int?
    private var paxBody = [UInt8]()
    private var sawHeader = false

    init(sink: TarSink, maxEntries: Int) { self.sink = sink; self.maxEntries = maxEntries }

    func feed(_ data: Data) throws {
        buffer.append(contentsOf: data)
        try drain()
        if position > 1 << 20 { buffer.removeFirst(position); position = 0 }
    }

    func finish() throws {
        switch state {
        case .done: return
        case .header where buffer.count == position: return
        default: throw PackageArchiveError.truncated
        }
    }

    // MARK: State machine

    private func drain() throws {
        while true {
            let available = buffer.count - position
            switch state {
            case .done:
                position = buffer.count
                return
            case .header:
                guard available >= 512 else { return }
                let block = buffer[position..<position + 512]
                position += 512
                try handle(header: Array(block))
            case .padding(let n):
                let skip = min(n, available)
                position += skip
                state = skip == n ? .header : .padding(n - skip)
                if skip < n { return }
            case .body(let remaining, let padding, let role):
                guard available > 0 || remaining == 0 else { return }
                let take = min(remaining, available)
                let slice = buffer[position..<position + take]
                position += take
                switch role {
                case .file: if take > 0 { try sink.write(slice) }
                case .pax, .globalPax: paxBody.append(contentsOf: slice)
                case .skip: break
                }
                if take < remaining { state = .body(remaining: remaining - take, padding: padding, role: role); return }
                try finishBody(role)
                state = padding == 0 ? .header : .padding(padding)
            }
        }
    }

    private func finishBody(_ role: Role) throws {
        switch role {
        case .file: try sink.end()
        case .skip: break
        case .pax:
            let records = try Self.parsePax(paxBody)
            if let path = records["path"] { paxPath = path }
            if let size = records["size"] {
                guard let parsed = Int(size), parsed >= 0 else { throw PackageArchiveError.badTar("bad pax size") }
                paxSize = parsed
            }
            paxBody = []
        case .globalPax:
            if let comment = try Self.parsePax(paxBody)["comment"] { sink.globalComment(comment) }
            paxBody = []
        }
    }

    private func handle(header block: [UInt8]) throws {
        if block.allSatisfy({ $0 == 0 }) { state = .done; return }
        entries += 1
        if entries > maxEntries { throw PackageArchiveError.tooManyEntries }
        try Self.verifyChecksum(block)
        guard block[257..<262].elementsEqual("ustar".utf8) else { throw PackageArchiveError.badTar("not a ustar archive") }
        guard block[124] & 0x80 == 0 else { throw PackageArchiveError.unsupportedTar("binary size field") }
        let size = try paxSize ?? Self.octal(block[124..<136], what: "size")
        let flag = block[156]
        let posix = block[262] == 0
        let name = Self.string(block[0..<100])
        let prefix = posix ? Self.string(block[345..<500]) : ""
        let basePath = prefix.isEmpty ? name : prefix + "/" + name
        let path = paxPath ?? basePath
        let padded = (512 - size % 512) % 512

        switch flag {
        case 0x78: // x
            guard size <= 1 << 20 else { throw PackageArchiveError.badTar("oversized pax header") }
            paxBody = []
            state = .body(remaining: size, padding: padded, role: .pax)
        case 0x67: // g
            guard size <= 1 << 20 else { throw PackageArchiveError.badTar("oversized pax header") }
            paxBody = []
            state = .body(remaining: size, padding: padded, role: .globalPax)
        case 0x4C, 0x4B: // GNU long name / link name
            throw PackageArchiveError.unsupportedTar("GNU long names")
        case 0x30, 0x00, 0x37: // regular (7 = contiguous)
            try sink.begin(TarEntry(path: path, kind: .file, size: size))
            paxPath = nil; paxSize = nil
            if size == 0 { try sink.end(); state = .header } else { state = .body(remaining: size, padding: padded, role: .file) }
        case 0x35: // directory
            try sink.begin(TarEntry(path: path, kind: .directory, size: 0))
            paxPath = nil; paxSize = nil
            state = .header
        default: // hard link, symlink, devices, fifo, anything else: never written
            try sink.begin(TarEntry(path: path, kind: .skipped, size: size))
            paxPath = nil; paxSize = nil
            state = size == 0 ? .header : .body(remaining: size, padding: padded, role: .skip)
        }
    }

    // MARK: Header fields

    private static func verifyChecksum(_ block: [UInt8]) throws {
        let stored = try octal(block[148..<156], what: "checksum")
        var unsigned = 0, signed = 0
        for (i, byte) in block.enumerated() {
            let value = (148..<156).contains(i) ? 0x20 : byte
            unsigned += Int(value); signed += Int(Int8(bitPattern: value))
        }
        guard stored == unsigned || stored == signed else { throw PackageArchiveError.badTar("header checksum") }
    }

    private static func octal(_ field: ArraySlice<UInt8>, what: String) throws -> Int {
        let digits = field.prefix { $0 != 0 && $0 != 0x20 }.drop { $0 == 0x20 }
        if digits.isEmpty { return 0 }
        var value = 0
        for d in digits {
            guard (0x30...0x37).contains(d) else { throw PackageArchiveError.badTar("bad \(what) field") }
            value = value * 8 + Int(d - 0x30)
            guard value <= Int.max / 16 else { throw PackageArchiveError.badTar("bad \(what) field") }
        }
        return value
    }

    private static func string(_ field: ArraySlice<UInt8>) -> String {
        String(decoding: field.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// `"<len> key=value\n"` records. The length counts the whole record, including its own digits.
    static func parsePax(_ body: [UInt8]) throws -> [String: String] {
        var result: [String: String] = [:]
        var i = 0
        while i < body.count {
            // `length` comes from the archive: compare it to what is left before adding it to anything.
            guard let space = body[i...].firstIndex(of: 0x20),
                  let length = Int(String(decoding: body[i..<space], as: UTF8.self)),
                  length > space - i + 1, length <= body.count - i, body[i + length - 1] == 0x0A else {
                throw PackageArchiveError.badTar("bad pax record")
            }
            let text = String(decoding: body[(space + 1)..<(i + length - 1)], as: UTF8.self)
            if let eq = text.firstIndex(of: "=") { result[String(text[..<eq])] = String(text[text.index(after: eq)...]) }
            i += length
        }
        return result
    }
}
