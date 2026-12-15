import EditRunKit
import SwiftUI
import UniformTypeIdentifiers

/// Which import the project list was asked to start.
enum ImportRequest: Equatable {
    case zip
    case gitHub
}

/// Everything the project list shows for an import: the zip picker, the GitHub sheet, progress for a zip, the bundle ID
/// collision alert, the failure alert and the report. Alerts and the report wait until the GitHub sheet is gone, so
/// nothing is presented over a sheet that is closing.
struct ProjectImportPresentation: ViewModifier {
    let model: ProjectImportModel
    let hasToken: Bool
    @Binding var request: ImportRequest?
    /// Reloads the list and opens the imported project.
    let onImported: (Project) -> Void
    var gitHubSeed = ""

    /// Long enough for an alert's closing animation, so the next one isn't dropped.
    private static let alertCloseDelay: Duration = .milliseconds(450)

    @State private var isSheetVisible = false
    @State private var choice: Choice?
    @State private var failure: String?
    @State private var finished: FinishedImport?
    /// The project the report is about, opened when the report closes, by Done or by a swipe.
    @State private var reportedProject: Project?

    private struct Choice: Identifiable {
        let existing: Project
        let refusal: ProjectImportModel.ReplaceRefusal?
        var id: String { existing.id.uuidString + (refusal.map { "\($0)" } ?? "") }
    }

    func body(content: Content) -> some View {
        content
            .copyingFileImporter(isPresented: binding(.zip), allowedContentTypes: [.zip]) { model.importZip($0) }
            .sheet(isPresented: binding(.gitHub), onDismiss: sheetDidClose) {
                GitHubImportSheet(model: model, hasToken: hasToken, initialText: gitHubSeed)
                    .onAppear { isSheetVisible = true }
            }
            .overlay(alignment: .bottom) {
                if model.isWorking && request != .gitHub && !isSheetVisible { ImportProgressBar(model: model) }
            }
            .alert("Project Already Exists", isPresented: isShowing($choice),
                   presenting: choice) { choice in
                Button("Replace “\(choice.existing.name)”", role: .destructive) { model.replace() }
                Button("Import as Copy") { model.importAsCopy() }
                Button("Cancel", role: .cancel) { model.cancel() }
            } message: { choice in
                Text(choice.refusal?.message ?? "“\(choice.existing.name)” has the same app ID. Replace keeps its chats, and its “Before import” checkpoint can undo it.")
            }
            .alert("Couldn't Import", isPresented: isShowing($failure)) {
                Button("OK", role: .cancel) { model.dismiss() }
            } message: {
                Text(failure ?? "")
            }
            .sheet(item: $finished, onDismiss: reportDidClose) { finished in
                ImportReportSheet(finished: finished) { self.finished = nil }
            }
            .onChange(of: model.phase) { handle(model.phase) }
    }

    /// Acts on a phase once no sheet is in the way; while the GitHub sheet is up, closes it for anything but an error.
    private func handle(_ phase: ProjectImportModel.Phase) {
        if request == .gitHub || isSheetVisible {
            switch phase {
            case .needsChoice, .finished: request = nil
            default: break
            }
            return
        }
        switch phase {
        case .needsChoice(let existing, let refusal):
            // A refused Replace comes back while the alert may still be up, and an alert that is up doesn't redraw
            // for a new value: close it first, then present the refusal once it has gone.
            let next = Choice(existing: existing, refusal: refusal)
            Task { @MainActor in
                if choice != nil {
                    choice = nil
                    try? await Task.sleep(for: Self.alertCloseDelay)
                } else {
                    await Task.yield()
                }
                choice = next
            }
        case .finished(let project, let report):
            model.dismiss()
            if let report {
                reportedProject = project
                finished = FinishedImport(project: project, report: report)
            } else {
                onImported(project)
            }
        case .failed(let message): failure = message
        case .idle, .fetching, .mapping, .committing: break
        }
    }

    private func reportDidClose() {
        guard let project = reportedProject else { return }
        reportedProject = nil
        onImported(project)
    }

    private func sheetDidClose() {
        isSheetVisible = false
        // A failure was already shown in the sheet; closing it means the person is done with it.
        if case .failed = model.phase { model.dismiss(); return }
        handle(model.phase)
    }

    private func binding(_ kind: ImportRequest) -> Binding<Bool> {
        Binding(get: { request == kind }, set: { if !$0, request == kind { request = nil } })
    }

    private func isShowing<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

/// A zip import in flight: what it's doing and Cancel, over the bottom of the list.
private struct ImportProgressBar: View {
    let model: ProjectImportModel

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(ImportProgressText.text(for: model.phase)).frame(maxWidth: .infinity, alignment: .leading)
            Button("Cancel", action: model.cancel)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
    }
}
