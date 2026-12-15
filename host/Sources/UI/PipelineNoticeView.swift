import EditRunKit
import SwiftUI

/// One-line strip under the file tabs for what the pipeline wants the user to know that isn't a
/// compile error: restart required, toolchain busy, and where the launch of the build stands.
struct PipelineNoticeView: View {
    let needsRestart: Bool
    let notice: String?
    let launch: LaunchStatus
    /// Starts a certificate import; offered when a missing or rejected certificate blocked the launch.
    var onImportCertificate: (() -> Void)?
    /// The store that installed Appwright, when known: it names the button and the instructions.
    var store: SigningStore?
    /// Why the app crashed, when its capture files said; the notice then offers Show log.
    var crash: GuestCrashReport?
    var onShowLog: ((GuestCrashReport) -> Void)?

    var body: some View {
        if let line = Self.line(needsRestart: needsRestart, notice: notice, launch: launch, store: store) {
            HStack(spacing: 6) {
                Image(systemName: line.symbol).foregroundStyle(line.tint)
                Text(line.text).lineLimit(3).foregroundStyle(line.tint == .secondary ? Color.secondary : Color.primary)
                Spacer(minLength: 0)
                if let crash, let onShowLog {
                    Button("Show log") { onShowLog(crash) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                if launch.needsCertificate, let onImportCertificate {
                    Button(StoreCopy.noticeImportLabel(store), action: onImportCertificate)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .font(.caption)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(line.tint.opacity(0.08))
            .transition(.opacity)
            .accessibilityElement(children: .combine)
        }
    }

    struct Line: Equatable {
        let symbol: String
        let text: String
        let tint: Color
    }

    /// Highest-priority message wins: restart > notice (busy…) > launch.
    static func line(needsRestart: Bool, notice: String?, launch: LaunchStatus, store: SigningStore? = nil) -> Line? {
        if needsRestart {
            return Line(symbol: "arrow.clockwise.circle.fill", text: BuildPipeline.relinkMessage, tint: .orange)
        }
        if let notice { return Line(symbol: "exclamationmark.triangle.fill", text: notice, tint: .orange) }
        switch launch {
        case .none: return nil
        case .preparing:
            return Line(symbol: "arrow.up.forward.app", text: "Starting the app…", tint: .secondary)
        case .running:
            return Line(symbol: "checkmark.circle.fill", text: "App running.", tint: .green)
        case .exited(.crashed, let detail, let ranForMs):
            return Line(symbol: "exclamationmark.octagon.fill", text: crashText(detail, ranForMs), tint: .red)
        case .exited:
            return nil
        case .blocked(let outcome, let detail):
            return Line(symbol: "xmark.octagon.fill", text: blockedText(outcome, detail, store: store), tint: .red)
        }
    }

    private static func crashText(_ detail: String?, _ ranForMs: Double?) -> String {
        let ran = ranForMs.map { " It ran for \(LaunchStatus.ranForDescription(ms: $0))." } ?? ""
        return "App stopped (crashed).\(ran)\(detail.map { " \($0)" } ?? "")"
    }

    static func blockedText(_ outcome: GuestLaunchRecord.Outcome, _ detail: String?, store: SigningStore? = nil) -> String {
        switch outcome {
        case .certificateMissing: "No signing certificate. \(StoreCopy.importCertificateHint(store))"
        case .signatureRejected: StoreCopy.signatureRejectedHint(store)
        case .extensionMissing: StoreCopy.runtimeMissingHint(store)
        default: "Couldn't launch the app\(detail.map { ": \($0)" } ?? ".")"
        }
    }
}
