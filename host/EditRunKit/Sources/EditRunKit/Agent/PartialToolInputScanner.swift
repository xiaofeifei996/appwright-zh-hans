import Foundation

/// Reads the `name` and `contents` of a tool input that is still streaming in as partial JSON.
///
/// It never parses the buffer as a whole (it isn't valid JSON yet). It is a small state machine fed each chunk once,
/// so a chunk costs the chunk's size, not the file's. Text shows only once it is decoded: an escape split across
/// chunks, or a surrogate pair's first half, waits for the rest. Malformed input stops the scan quietly.
struct PartialToolInputScanner: Sendable {
    static let tailLineLimit = 4
    static let lineLengthLimit = 120

    /// The file name, set once its closing quote has arrived.
    private(set) var name: String?
    /// The decoded text of `contents` so far (CRLF kept as sent).
    private(set) var contents = ""
    private(set) var isContentsComplete = false

    private var completedTail: [String] = []
    private var completedLines = 0
    private var currentLine = ""
    private var currentLineScalars = 0
    private var currentLineStarted = false

    private enum Mode: Sendable {
        case beforeObject, keyOrEnd, key, colon, value, string(Target), skipping, dead
    }
    private enum Target: Sendable { case name, contents }

    private var mode = Mode.beforeObject
    private var decoder = JSONStringDecoder()
    private var keyBuffer = ""
    private var pendingKey = ""
    private var pendingName = ""
    private var skip = SkipState()

    var lineCount: Int { completedLines + (currentLineStarted ? 1 : 0) }

    var tailLines: [String] {
        Array((completedTail + (currentLineStarted ? [currentLine] : [])).suffix(Self.tailLineLimit))
    }

    mutating func feed(_ chunk: String) {
        for scalar in chunk.unicodeScalars { consume(scalar) }
    }

    // MARK: State machine

    private mutating func consume(_ scalar: Unicode.Scalar) {
        switch mode {
        case .dead: return
        case .beforeObject:
            if scalar.isJSONSpace { return }
            mode = scalar == "{" ? .keyOrEnd : .dead
        case .keyOrEnd:
            if scalar.isJSONSpace || scalar == "," { return }
            switch scalar {
            case "\"": keyBuffer = ""; decoder = JSONStringDecoder(); mode = .key
            default: mode = .dead  // "}" ends the object; anything else isn't an object
            }
        case .key:
            var key = keyBuffer
            switch decoder.consume(scalar, emit: { key.unicodeScalars.append($0) }) {
            case .continuing: keyBuffer = key
            case .ended: pendingKey = key; mode = .colon
            case .malformed: mode = .dead
            }
        case .colon:
            if scalar.isJSONSpace { return }
            mode = scalar == ":" ? .value : .dead
        case .value:
            if scalar.isJSONSpace { return }
            startValue(scalar)
        case .string(let target):
            consumeString(scalar, into: target)
        case .skipping:
            if skip.consume(scalar) { mode = .keyOrEnd }
        }
    }

    private mutating func startValue(_ scalar: Unicode.Scalar) {
        decoder = JSONStringDecoder()
        if scalar == "\"", let target = Self.target(for: pendingKey) {
            if target == .name { pendingName = "" }
            mode = .string(target)
        } else {
            skip = SkipState()
            _ = skip.consume(scalar)
            mode = .skipping
        }
    }

    private static func target(for key: String) -> Target? {
        switch key {
        case "name": .name
        case "contents": .contents
        default: nil
        }
    }

    private mutating func consumeString(_ scalar: Unicode.Scalar, into target: Target) {
        var emitted: [Unicode.Scalar] = []
        let result = decoder.consume(scalar, emit: { emitted.append($0) })
        switch target {
        case .name: pendingName.unicodeScalars.append(contentsOf: emitted)
        case .contents: for emittedScalar in emitted { appendToContents(emittedScalar) }
        }
        switch result {
        case .continuing: break
        case .malformed: mode = .dead
        case .ended:
            if target == .name { name = pendingName } else { isContentsComplete = true }
            mode = .keyOrEnd
        }
    }

    private mutating func appendToContents(_ scalar: Unicode.Scalar) {
        contents.unicodeScalars.append(scalar)
        switch scalar {
        case "\n":
            completedTail.append(currentLine)
            if completedTail.count > Self.tailLineLimit { completedTail.removeFirst() }
            completedLines += 1
            currentLine = ""; currentLineScalars = 0; currentLineStarted = false
        case "\r":
            break  // part of a CRLF line end (or stray); never drawn
        default:
            currentLineStarted = true
            if currentLineScalars < Self.lineLengthLimit {
                currentLine.unicodeScalars.append(scalar)
                currentLineScalars += 1
            }
        }
    }
}

// MARK: - JSON string decoding

/// Decodes the body of one JSON string a scalar at a time, from just after its opening quote to its closing one.
private struct JSONStringDecoder: Sendable {
    enum Result { case continuing, ended, malformed }

    private enum State: Sendable { case plain, escape, hex(digits: Int, value: UInt32) }
    private var state = State.plain
    /// A `\uD83D`-style first half waiting for its second half.
    private var highSurrogate: UInt32?
    private static let replacement = Unicode.Scalar(0xFFFD)!

    mutating func consume(_ scalar: Unicode.Scalar, emit: (Unicode.Scalar) -> Void) -> Result {
        switch state {
        case .plain:
            if scalar == "\\" { state = .escape; return .continuing }
            flushLoneSurrogate(emit)
            if scalar == "\"" { return .ended }
            emit(scalar)
            return .continuing
        case .escape:
            if scalar == "u" { state = .hex(digits: 0, value: 0); return .continuing }
            flushLoneSurrogate(emit)
            state = .plain
            guard let decoded = Self.simpleEscape(scalar) else { return .malformed }
            emit(decoded)
            return .continuing
        case .hex(let digits, let value):
            guard let nibble = scalar.hexValue else { return .malformed }
            let next = value << 4 | nibble
            guard digits + 1 == 4 else { state = .hex(digits: digits + 1, value: next); return .continuing }
            state = .plain
            finishUnicodeEscape(next, emit)
            return .continuing
        }
    }

    private mutating func finishUnicodeEscape(_ unit: UInt32, _ emit: (Unicode.Scalar) -> Void) {
        if let high = highSurrogate {
            highSurrogate = nil
            if (0xDC00...0xDFFF).contains(unit) {
                emit(Unicode.Scalar(0x10000 + ((high - 0xD800) << 10) + (unit - 0xDC00)) ?? Self.replacement)
                return
            }
            emit(Self.replacement)
        }
        switch unit {
        case 0xD800...0xDBFF: highSurrogate = unit
        case 0xDC00...0xDFFF: emit(Self.replacement)
        default: emit(Unicode.Scalar(unit) ?? Self.replacement)
        }
    }

    private mutating func flushLoneSurrogate(_ emit: (Unicode.Scalar) -> Void) {
        guard highSurrogate != nil else { return }
        highSurrogate = nil
        emit(Self.replacement)
    }

    private static func simpleEscape(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        switch scalar {
        case "n": "\n"
        case "t": "\t"
        case "r": "\r"
        case "b": "\u{8}"
        case "f": "\u{C}"
        case "\"", "\\", "/": scalar
        default: nil
        }
    }
}

/// Steps over a value the scanner doesn't read (a number, a nested object or array, another key's string).
private struct SkipState: Sendable {
    private var depth = 0
    private var inString = false
    private var escaped = false
    private var started = false

    /// True once the value is over: the delimiter that follows it (`,` or `}`) has arrived.
    mutating func consume(_ scalar: Unicode.Scalar) -> Bool {
        if inString {
            if escaped { escaped = false } else if scalar == "\\" { escaped = true } else if scalar == "\"" {
                inString = false
                if depth == 0 { started = false }  // a bare string value is complete; wait for the delimiter
            }
            return false
        }
        switch scalar {
        case "\"": inString = true; started = true
        case "{", "[": depth += 1; started = true
        case "}", "]":
            if depth == 0 { return true }
            depth -= 1
        case ",": if depth == 0 { return true }
        default: started = true
        }
        return false
    }
}

private extension Unicode.Scalar {
    var isJSONSpace: Bool { self == " " || self == "\n" || self == "\r" || self == "\t" }

    var hexValue: UInt32? {
        switch value {
        case 0x30...0x39: value - 0x30
        case 0x41...0x46: value - 0x41 + 10
        case 0x61...0x66: value - 0x61 + 10
        default: nil
        }
    }
}
