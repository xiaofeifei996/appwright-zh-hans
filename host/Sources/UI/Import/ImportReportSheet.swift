import EditRunKit
import SwiftUI
import UIKit

/// A finished import whose report has something to say.
struct FinishedImport: Identifiable {
    let project: Project
    let report: ImportReport
    var id: UUID { project.id }
}

/// What an import changed on the way in: counts, renames, skips and warnings. Copy puts the whole report on the
/// pasteboard; Done opens the project.
struct ImportReportSheet: View {
    let finished: FinishedImport
    let onDone: () -> Void

    @State private var didCopy = false

    private var report: ImportReport { finished.report }

    var body: some View {
        NavigationStack {
            List {
                Section("Imported") {
                    LabeledContent("Swift Files", value: "\(report.sourceCount)")
                    LabeledContent("Assets", value: "\(report.assetCount)")
                    LabeledContent("Packages", value: "\(report.packageCount)")
                }
                if !report.warnings.isEmpty {
                    Section("Warnings") {
                        ForEach(Array(report.warnings.enumerated()), id: \.offset) { _, warning in
                            Label {
                                Text(warning.text)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            }
                        }
                    }
                }
                if !report.renames.isEmpty {
                    Section("Renamed") {
                        ForEach(report.renames, id: \.from) { rename in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rename.to)
                                Text(rename.from).font(.footnote).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                if !report.skips.isEmpty || !report.skippedKinds.isEmpty {
                    Section {
                        ForEach(report.skippedKinds, id: \.label) { kind in
                            LabeledContent(kind.label, value: "\(kind.count)")
                        }
                        ForEach(report.skips, id: \.path) { skip in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(skip.path)
                                Text(skip.reason.text.prefix(1).uppercased() + skip.reason.text.dropFirst())
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    } header: {
                        Text("Not Imported")
                    } footer: {
                        Text("Appwright projects hold Swift files and assets, so other files are left out.")
                    }
                }
            }
            .navigationTitle(finished.project.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc", action: copy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                }
            }
        }
        .sensoryFeedback(.success, trigger: didCopy)
    }

    private func copy() {
        UIPasteboard.general.string = report.plainText
        didCopy = true
    }
}
