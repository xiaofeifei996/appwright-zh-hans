import EditRunKit
import SwiftUI

/// A Developer row that opens a presentation, for the scenes that open one without a tap.
enum DeveloperTool { case shareRuns, lab }

/// What the Developer rows present: the share sheet, the Lab cover and the "nothing to share" alert. Owned by
/// `DeveloperView` (which stays mounted while a screen is pushed) and presented from its Form by
/// `developerPresentations(env:_:)`: a presentation attached to a row's Section is torn down when the row
/// re-renders, which closed the share sheet straight after it opened.
@MainActor @Observable
final class DeveloperPresentations {
    var isShowingLab = false
    fileprivate var runsArchive: SharedRunsArchive?
    var exportMessage: String?

    func shareRuns(documents: URL) {
        do {
            runsArchive = SharedRunsArchive(url: try RunsExporter.live(documents: documents).makeArchive())
        } catch RunsExporter.ExportError.noRuns {
            exportMessage = "No runs have been recorded yet."
        } catch {
            exportMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    func open(_ tool: DeveloperTool, documents: URL) {
        switch tool {
        case .shareRuns: shareRuns(documents: documents)
        case .lab: isShowingLab = true
        }
    }
}

extension View {
    /// The Developer tools' cover, share sheet and alert, attached to a view that stays mounted.
    func developerPresentations(_ presentations: DeveloperPresentations) -> some View {
        modifier(DeveloperPresentationsModifier(presentations: presentations))
    }
}

private struct DeveloperPresentationsModifier: ViewModifier {
    @Bindable var presentations: DeveloperPresentations

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $presentations.isShowingLab) { LabView() }
            .sheet(item: $presentations.runsArchive) { file in
                ActivitySheet(items: [file.url]) { _, _, _ in presentations.runsArchive = nil }
            }
            .alert("Nothing to Share", isPresented: isShowingExportMessage) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(presentations.exportMessage ?? "")
            }
    }

    private var isShowingExportMessage: Binding<Bool> {
        Binding(get: { presentations.exportMessage != nil }, set: { if !$0 { presentations.exportMessage = nil } })
    }
}

private struct SharedRunsArchive: Identifiable {
    let url: URL
    var id: URL { url }
}
