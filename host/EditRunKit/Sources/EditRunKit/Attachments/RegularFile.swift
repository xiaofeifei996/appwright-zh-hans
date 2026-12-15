import Foundation

/// Only plain files count as attachments. A symlink (which `attributesOfItem` reports as itself, with the link's own
/// few bytes), a directory or a device is never staged, listed or read, so nothing outside `Attachments/` is reachable
/// through it and no size can be understated.
enum RegularFile {
    /// The size in bytes of the regular file at `url`, or nil when it is missing or is anything else.
    static func size(at url: URL) -> Int? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return attributes[.size] as? Int
    }
}

/// Every attachment name a project has ever used, kept in a hidden file beside the attachments. A deleted file's name
/// stays taken, so a thread that mentions it can never end up reading a different file under the same name.
struct AttachmentReservations: Sendable {
    static let fileName = ".reserved.json"
    let directory: URL

    private var file: URL { directory.appendingPathComponent(Self.fileName) }

    func names() -> Set<String> {
        guard let data = try? Data(contentsOf: file),
              let names = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(names)
    }

    /// Adds `new` to the reserved names, written atomically. Throws when the file can't be written, so a name is never
    /// handed out without its reservation.
    func reserve(_ new: [String]) throws {
        guard !new.isEmpty else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let all = names().union(new).sorted()
        try JSONEncoder().encode(all).write(to: file, options: .atomic)
    }
}
