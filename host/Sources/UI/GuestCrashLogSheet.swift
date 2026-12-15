import EditRunKit
import SwiftUI

/// What the Show log sheet is presenting. `Identifiable` so a sheet can be driven by it.
struct GuestCrashLogItem: Identifiable, Equatable {
    let id = UUID()
    let report: GuestCrashReport
}

/// The crash record, its frames and the end of the app's output, selectable, with a Copy button.
struct GuestCrashLogSheet: View {
    let report: GuestCrashReport
    @State private var didCopy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    section("Crash") {
                        Text(report.summary.reasonLine.isEmpty ? "The app stopped without a recorded reason." : report.summary.reasonLine)
                            .foregroundStyle(.primary)
                        if report.kind == .signal, let address = report.faultAddress {
                            Text("Fault address \(address)").foregroundStyle(.secondary)
                        }
                    }
                    if !report.frames.isEmpty {
                        section("Frames") {
                            Text(report.frames.joined(separator: "\n"))
                        }
                    }
                    section("Output") {
                        Text(report.logTail.isEmpty ? GuestCrashPresentation.noOutput : report.logTail)
                            .foregroundStyle(report.logTail.isEmpty ? .secondary : .primary)
                        if report.logTruncated {
                            Text("Output was cut at 1 MB.").foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .navigationTitle("Crash Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc", action: copy)
                }
                ToolbarItem(placement: .cancellationAction) { SheetCloseButton() }
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LocalizedStringKey(title)).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func copy() {
        UIPasteboard.general.string = GuestCrashPresentation.copyText(report)
        didCopy = true
    }
}
