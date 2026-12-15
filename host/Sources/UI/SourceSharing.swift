import EditRunKit
import SwiftUI

/// Share Source…: writes a project's source zip to a temp folder off the main actor, then hands it to the share
/// sheet (Save to Files, AirDrop…). The temp folder goes away when the sheet closes. Owned by a view that stays
/// mounted and presented from it by `sourceSharing(_:)`.
@MainActor @Observable
final class SourceSharing {
    struct Archive: Identifiable {
        let id = UUID()
        let url: URL
        /// The `share-<uuid>` folder holding `url`.
        var directory: URL { url.deletingLastPathComponent() }
    }

    fileprivate var archive: Archive?
    var errorMessage: String?
    private(set) var isPreparing = false

    func share(projectID: UUID, store: ProjectStore) {
        guard !isPreparing else { return }
        isPreparing = true
        Task {
            defer { isPreparing = false }
            do {
                archive = try await Task.detached(priority: .userInitiated) { try Self.makeArchive(projectID: projectID, store: store) }.value
            } catch {
                errorMessage = error.localizedDescription.prefix(1).uppercased() + error.localizedDescription.dropFirst() + "."
            }
        }
    }

    nonisolated private static func makeArchive(projectID: UUID, store: ProjectStore) throws -> Archive {
        let project = try store.load(projectID)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(SourceArchive.fileName(for: project))
        do {
            try SourceArchive.write(project: project, dir: store.directory(projectID), to: url)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return Archive(url: url)
    }

    fileprivate func finish(_ archive: Archive) {
        try? FileManager.default.removeItem(at: archive.directory)
        if self.archive?.id == archive.id { self.archive = nil }
    }
}

extension View {
    /// The share sheet and error alert for `sharing`.
    func sourceSharing(_ sharing: SourceSharing) -> some View {
        modifier(SourceSharingModifier(sharing: sharing))
    }
}

private struct SourceSharingModifier: ViewModifier {
    @Bindable var sharing: SourceSharing

    func body(content: Content) -> some View {
        content
            .sheet(item: $sharing.archive) { archive in
                ActivitySheet(items: [archive.url]) { _, _, _ in sharing.finish(archive) }
            }
            .alert("Couldn't Share Source", isPresented: Binding(get: { sharing.errorMessage != nil },
                                                                 set: { if !$0 { sharing.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(sharing.errorMessage ?? "")
            }
    }
}
