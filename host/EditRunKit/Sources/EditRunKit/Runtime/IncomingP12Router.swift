import Foundation
import Observation
import os

/// A .p12 that arrived from outside the app (Files, a share sheet's "Open in", a signer), held only while its
/// password is asked for.
public struct IncomingP12: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let name: String
    public let data: Data
}

/// Routes a .p12/.pfx file URL the system hands the app into the same import flow as the in-app picker: the bytes
/// are read once, the password is asked for, and the coordinator imports. A copy iOS made into the app's own
/// folders (Documents/Inbox, tmp) is deleted as soon as it is read; a file opened in place is never touched.
@MainActor @Observable
public final class IncomingP12Router {
    public typealias Read = @Sendable (URL) async throws -> Data

    /// The file waiting for its password.
    public private(set) var incoming: IncomingP12?
    /// Why the last file couldn't be opened, for an alert. Cleared by `clear`.
    public private(set) var notice: String?

    /// Counts opens; only the latest one may publish, so a slow (iCloud) read can't replace a newer file.
    private static let log = Logger(subsystem: "studio.blackpaw.appwright", category: "p12-import")

    @ObservationIgnored private var latestOpen = 0
    @ObservationIgnored private let ownedFolders: [URL]
    @ObservationIgnored private let read: Read
    @ObservationIgnored private let remove: @Sendable (URL) -> Void

    public init(ownedFolders: [URL], read: @escaping Read = { try await P12FileReader.read($0) },
                remove: @escaping @Sendable (URL) -> Void = { try? FileManager.default.removeItem(at: $0) }) {
        self.ownedFolders = ownedFolders
        self.read = read
        self.remove = remove
    }

    /// The folders iOS copies incoming documents into.
    public static var systemOwnedFolders: [URL] { PickedCopy.systemOwnedFolders }

    public static func claims(_ url: URL) -> Bool {
        url.isFileURL && ["p12", "pfx"].contains(url.pathExtension.lowercased())
    }

    /// True when `url` is a certificate file (handled here, asynchronously); false lets the caller try other handlers.
    @discardableResult
    public func handle(_ url: URL) -> Bool {
        guard Self.claims(url) else { return false }
        Task { await receive(url) }
        return true
    }

    /// Opens a file the user chose in the app's own picker, which also accepts mislabelled files, so unlike
    /// `handle` it does not check the extension.
    public func receive(_ url: URL) async {
        latestOpen += 1
        let open = latestOpen
        notice = nil
        defer { removeIfOwnedCopy(url) }
        let result: Result<IncomingP12, Error>
        do {
            result = .success(IncomingP12(name: url.lastPathComponent, data: try await read(url)))
        } catch {
            result = .failure(error)
        }
        guard open == latestOpen else { return }
        switch result {
        case .success(let file):
            incoming = file
        case .failure(let rejection as CertificateImportRejection):
            incoming = nil
            notice = rejection.localizedDescription
        case .failure(let failure):
            incoming = nil
            Self.log.error("p12 read failed for \(url.lastPathComponent, privacy: .public): \(String(describing: failure), privacy: .public)")
            notice = "Couldn't read that file: \(failure.localizedDescription)"
        }
    }

    /// Drops the file's bytes: on success, cancel and dismiss. With an `id`, only if that file is still the
    /// one waiting, so finishing an older prompt never discards a newer file.
    public func clear(_ id: IncomingP12.ID? = nil) {
        guard id == nil || incoming?.id == id else { return }
        incoming = nil
        notice = nil
    }

    /// The notice was shown; a file that arrived since stays.
    public func dismissNotice() { notice = nil }

    private func removeIfOwnedCopy(_ url: URL) {
        PickedCopy.discard(url, ownedFolders: ownedFolders, remove: remove)
    }
}
