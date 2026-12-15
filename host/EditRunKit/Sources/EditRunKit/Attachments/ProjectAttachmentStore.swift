import Foundation

public enum ProjectAttachmentError: Error, Equatable, LocalizedError {
    case notFound(String)
    public var errorDescription: String? {
        switch self {
        case .notFound(let name): "No attachment named \(name)."
        }
    }
}

/// A picked file copied out of its security scope, waiting to be sent. It lives in a staging folder until `commit`.
public struct StagedAttachment: Equatable, Sendable {
    public let url: URL
    public let originalName: String
    public let kind: AssetKind
    public let bytes: Int
    public init(url: URL, originalName: String, kind: AssetKind, bytes: Int) {
        self.url = url; self.originalName = originalName; self.kind = kind; self.bytes = bytes
    }
}

/// A project's `Attachments/` folder: files the user showed the agent. It is never bundled into the app and has its
/// own quota, apart from `Assets/`. The disk is the only state.
public struct ProjectAttachmentStore: Sendable {
    public static let folderName = "Attachments"

    public let directory: URL
    /// Bytes the folder may hold.
    public let quota: Int

    public init(directory: URL, quota: Int = AttachmentLimits.projectBytes) {
        self.directory = directory
        self.quota = quota
    }

    // MARK: Staging

    /// Copies a picked file into `staging` after checking its type, size and first bytes. The copy happens inside the
    /// caller's security-scoped access, so the caller can drop that access straight after.
    public func stage(from source: URL, originalName: String, into staging: URL) -> Result<StagedAttachment, AttachmentReject> {
        Self.stage(from: source, originalName: originalName, into: staging)
    }

    /// `stage` needs no project, so the new-app prompt can use it before a project exists.
    public static func stage(from source: URL, originalName: String, into staging: URL) -> Result<StagedAttachment, AttachmentReject> {
        let fm = FileManager.default
        let name: String
        switch AttachmentName.sanitize(originalName, taken: []) {
        case .failure(let reject): return .failure(reject)
        case .success(let ok): name = ok
        }
        guard let kind = AssetKind(fileName: name), let size = RegularFile.size(at: source) else {
            return .failure(.unreadable)
        }
        // A cheap refusal before copying; the copy's own size, below, is the one that counts.
        guard size <= AttachmentLimits.fileBytes else { return .failure(.tooLarge(size)) }
        let ext = AssetName.fileExtension(of: name)
        let target = staging.appendingPathComponent("\(UUID().uuidString).\(ext)")
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: target)
        } catch { return .failure(.unreadable) }
        // Everything is judged on the copy: a source swapped for a link mid-way yields a link here, which is refused.
        func refuse(_ reject: AttachmentReject) -> Result<StagedAttachment, AttachmentReject> {
            try? fm.removeItem(at: target)
            return .failure(reject)
        }
        guard let copied = RegularFile.size(at: target) else { return refuse(.unreadable) }
        guard copied <= AttachmentLimits.fileBytes else { return refuse(.tooLarge(copied)) }
        guard let handle = try? FileHandle(forReadingFrom: target) else { return refuse(.unreadable) }
        let prefix = (try? handle.read(upToCount: MagicBytes.prefixLength)) ?? Data()
        try? handle.close()
        guard MagicBytes.matches(extension: ext, prefix: prefix) else {
            return refuse(.contentMismatch(MagicBytes.expectation(extension: ext)))
        }
        return .success(StagedAttachment(url: target, originalName: originalName, kind: kind, bytes: copied))
    }

    /// The size of a staged file as it is on disk now, or why it can't be used. The recorded `bytes` is never trusted:
    /// the file may have changed, or been swapped for a link, since it was staged.
    public static func verifiedSize(of staged: StagedAttachment) -> Result<Int, AttachmentReject> {
        guard let size = RegularFile.size(at: staged.url) else { return .failure(.unreadable) }
        guard size <= AttachmentLimits.fileBytes else { return .failure(.tooLarge(size)) }
        return .success(size)
    }

    /// Moves staged files into the folder under sanitized, collision-free names. Throws `.projectFull` before moving
    /// anything when the files wouldn't fit; if a move fails part-way the earlier ones are put back.
    public func commit(_ staged: [StagedAttachment]) throws -> [AttachmentRef] {
        let fm = FileManager.default
        let existing = list()
        let sizes = try staged.map { try Self.verifiedSize(of: $0).get() }
        guard existing.reduce(0, { $0 + $1.bytes }) + sizes.reduce(0, +) <= quota else {
            throw AttachmentReject.projectFull
        }
        let reservations = AttachmentReservations(directory: directory)
        var taken = Set(existing.map(\.name)).union(reservations.names())
        var plan: [(StagedAttachment, AttachmentRef)] = []
        for (item, size) in zip(staged, sizes) {
            let name = try AttachmentName.sanitize(item.originalName, taken: taken).get()
            taken.insert(name)
            plan.append((item, AttachmentRef(name: name, kind: item.kind, bytes: size)))
        }
        guard !plan.isEmpty else { return [] }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        // Reserved before any move, and kept if a move fails: a name that may have been used is never offered again.
        try reservations.reserve(plan.map(\.1.name))
        var moved: [(from: URL, to: URL)] = []
        do {
            for (item, ref) in plan {
                let target = directory.appendingPathComponent(ref.name)
                try fm.moveItem(at: item.url, to: target)
                moved.append((item.url, target))
            }
        } catch {
            for pair in moved { try? fm.moveItem(at: pair.to, to: pair.from) }
            throw error
        }
        return plan.map(\.1)
    }

    // MARK: Reading

    /// Every recognised file in the folder, by name.
    public func list() -> [AttachmentRef] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.sorted().compactMap { name in
            guard AssetName.isPlainName(name), let kind = AssetKind(fileName: name),
                  let size = RegularFile.size(at: directory.appendingPathComponent(name)) else { return nil }
            return AttachmentRef(name: name, kind: kind, bytes: size)
        }
    }

    public func totalBytes() -> Int { list().reduce(0) { $0 + $1.bytes } }

    /// The attachment called `name`: an exact match, else one that differs only in case.
    public func find(_ name: String) -> AttachmentRef? {
        let all = list()
        return all.first { $0.name == name } ?? all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The file's location, for plain names of files that exist; nil for anything that could point elsewhere.
    public func url(for name: String) -> URL? {
        guard AssetName.isPlainName(name) else { return nil }
        let url = directory.appendingPathComponent(name)
        return RegularFile.size(at: url) == nil ? nil : url
    }

    /// The first `limit` bytes of the attachment.
    public func read(name: String, limit: Int) throws -> Data {
        guard let url = url(for: name) else { throw ProjectAttachmentError.notFound(name) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: limit) ?? Data()
    }

    public func delete(name: String) throws {
        guard let url = url(for: name) else { throw ProjectAttachmentError.notFound(name) }
        try FileManager.default.removeItem(at: url)
    }
}
