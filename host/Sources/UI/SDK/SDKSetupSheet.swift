import EditRunKit
import SwiftUI

/// The iOS SDK screen as the sheet offered at launch while the SDK is missing. It closes itself once the SDK is
/// installed; "Not now" leaves building off until the person comes back through Settings or a project's notice.
struct SDKSetupSheet: View {
    @Environment(SDKLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SDKVersionView(version: library.defaultVersion, ownsPrompts: true)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if library.defaultEntry?.model.isInstalled == true { Button("Done") { dismiss() } } else { Button("Not now") { dismiss() } }
                    }
                }
        }
    }
}

/// The strip a project shows while building is off: why, and a way to get the SDK.
struct SDKMissingNotice: View {
    @Environment(SDKLibrary.self) private var library

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { message; Spacer(minLength: 0); button }
            VStack(alignment: .leading, spacing: 6) { message; button }
        }
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08))
    }

    private var message: some View {
        Label { Text("Building needs the iOS SDK.") } icon: { Image(systemName: "shippingbox").foregroundStyle(.orange) }
    }

    private var button: some View {
        Button("Get the iOS SDK") { library.isPresentingSetup = true }
            .buttonStyle(.bordered)
            .controlSize(.small)
    }
}

extension SDKLibrary {
    /// The Settings row's status: the installed SDK, how many are installed, or what the default one is doing.
    var rowStatus: RowStatus {
        let installed = installedVersions
        switch installed.count {
        // With nothing installed, building is off: that is a warning here, though a single uninstalled version isn't.
        case 0:
            if case .missing? = defaultEntry?.model.phase { return RowStatus(text: "Not installed", tone: .warning, symbol: "exclamationmark.triangle.fill") }
            return defaultEntry?.model.rowStatus ?? RowStatus(text: "Not installed", tone: .warning, symbol: "exclamationmark.triangle.fill")
        case 1: return RowStatus(text: "iOS \(installed[0])")
        default: return RowStatus(text: "\(installed.count) installed")
        }
    }
}

extension SDKSetupModel {
    /// The Settings row's status.
    var rowStatus: RowStatus {
        switch phase {
        // A version that is simply not installed is available to download, not a problem.
        case .missing: RowStatus(text: "Not installed", symbol: "arrow.down.circle")
        case .outdated: RowStatus(text: "Update needed", tone: .warning, symbol: "exclamationmark.triangle.fill")
        case let .downloading(completed, total, isPaused):
            isPaused ? RowStatus(text: "Paused") : RowStatus(text: total > 0 ? "\(completed * 100 / total)%" : "Downloading", isBusy: true)
        case .importing: RowStatus(text: "Importing", isBusy: true)
        case .failed: RowStatus(text: "Needs attention", tone: .warning, symbol: "exclamationmark.triangle.fill")
        case .installed(let version, _): RowStatus(text: version.map { "iOS \($0)" } ?? "Included")
        }
    }
}
