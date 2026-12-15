import EditRunKit
import SwiftUI

/// Build status sheet: phase timings of the latest build, footprint delta, builds this
/// process, the last result per project, and a compact log of every build since launch.
struct BuildStatusView: View {
    let store: ProjectStore
    let session: BuildSession
    @State private var results: [ProjectResult] = []
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Pushed inside another stack (Settings → Developer): no stack or close button of its own.
    var isEmbedded = false

    var body: some View {
        if isEmbedded {
            content
        } else {
            NavigationStack {
                content.toolbar {
                    ToolbarItem(placement: .cancellationAction) { SheetCloseButton() }
                }
            }
        }
    }

    private var content: some View {
        List {
            summaryTiles
            if let latest = session.latest {
                latestSection(latest)
            }
            projectsSection
            logSection
        }
        .navigationTitle("Build Status")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: session.lastBuildRevision) { results = ProjectResult.load(from: store) }
    }

    private var summaryTiles: some View {
        Section {
            // Stacked at accessibility sizes, where three tiles side by side would break words.
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                StatTile(title: "Builds", value: "\(session.buildCount)", caption: "this process")
                StatTile(title: "Last", value: session.latest.map { Self.ms($0.report.timings.total) } ?? "—",
                         caption: session.latest.map { $0.report.succeeded ? "succeeded" : "failed" } ?? "no builds")
                StatTile(title: "Footprint", value: Self.delta(session.latest?.report.footprintDelta),
                         caption: session.latest.map { Self.footprintRange($0.report) } ?? "last build",
                         isWarning: (session.latest?.report.footprintDelta ?? 0) > Self.growthWarningBytes)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    private func latestSection(_ record: BuildRecord) -> some View {
        Section {
            ResultHeader(record: record)
            ForEach(BuildPhase.allCases) { phase in
                PhaseTimingRow(phase: phase, ms: record.report.timings[phase], total: record.report.timings.total)
            }
            LabeledContent("Total") {
                Text(Self.ms(record.report.timings.total)).monospacedDigit().fontWeight(.semibold)
            }
        } header: {
            Text("Last Build")
        }
    }

    @ViewBuilder private var projectsSection: some View {
        if !results.isEmpty {
            Section("Projects") {
                ForEach(results) { result in
                    HStack(spacing: 12) {
                        ResultIcon(succeeded: result.lastBuild?.succeeded)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(result.name)
                            if let last = result.lastBuild {
                                Text("\(last.summary) · \(last.finishedAt, format: .relative(presentation: .named))")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("Not built yet").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var logSection: some View {
        if !session.records.isEmpty {
            Section("Log") {
                ForEach(session.records.reversed()) { record in
                    LogLine(record: record)
                }
            }
        }
    }

    /// Footprint growth worth flagging per build (Gate 0's per-run budget is 50 MB over 10 runs).
    static let growthWarningBytes: Int64 = 10 << 20

    /// "142 → 147 MB" for the footprint tile.
    static func footprintRange(_ report: BuildReport) -> String {
        guard let before = report.footprintBefore, let after = report.footprintAfter else { return "not measured" }
        let mb = { (b: UInt64) in String(b >> 20) }
        return "\(mb(before)) → \(mb(after)) MB"
    }

    static func ms(_ value: Int?) -> String { value.map { "\($0) ms" } ?? "—" }

    static func bytes(_ value: UInt64?) -> String {
        value.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory) } ?? "—"
    }

    static func delta(_ value: Int64?) -> String {
        guard let value else { return "—" }
        let magnitude = ByteCountFormatter.string(fromByteCount: abs(value), countStyle: .memory)
        return (value >= 0 ? "+" : "−") + magnitude
    }
}

struct ProjectResult: Identifiable {
    let id: UUID
    let name: String
    let lastBuild: LastBuild?

    static func load(from store: ProjectStore) -> [ProjectResult] {
        store.list().projects.map { ProjectResult(id: $0.id, name: $0.name, lastBuild: try? store.lastBuild($0.id)) }
    }
}

private struct ResultHeader: View {
    let record: BuildRecord

    var body: some View {
        HStack(spacing: 12) {
            ResultIcon(succeeded: record.report.succeeded).font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.projectName).font(.headline)
                Text("Build #\(record.id) · \(record.report.summary) · \(record.finishedAt, format: .dateTime.hour().minute().second())")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct ResultIcon: View {
    let succeeded: Bool?

    var body: some View {
        switch succeeded {
        case true?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case false?: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case nil: Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
        }
    }
}

private struct PhaseTimingRow: View {
    let phase: BuildPhase
    let ms: Int?
    let total: Int

    var body: some View {
        HStack(spacing: 12) {
            Text(phase.shortTitle).frame(width: 72, alignment: .leading)
            GeometryReader { geo in
                Capsule().fill(.fill.tertiary)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Color.accentColor.gradient)
                            .frame(width: max(geo.size.width * fraction, ms == nil ? 0 : 4))
                    }
            }
            .frame(height: 6)
            Text(BuildStatusView.ms(ms))
                .monospacedDigit()
                .foregroundStyle(ms == nil ? .tertiary : .secondary)
                .frame(width: 64, alignment: .trailing)
        }
        .font(.subheadline)
    }

    private var fraction: CGFloat {
        guard let ms, total > 0 else { return 0 }
        return CGFloat(ms) / CGFloat(total)
    }
}

private struct LogLine: View {
    let record: BuildRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("#\(record.id)").foregroundStyle(.secondary)
                Text(record.report.succeeded ? "✓" : "✗")
                    .foregroundStyle(record.report.succeeded ? .green : .red)
                Text(record.projectName).lineLimit(1)
                Spacer()
                Text(record.finishedAt, format: .dateTime.hour().minute().second()).foregroundStyle(.secondary)
            }
            Text(phases).foregroundStyle(.secondary)
        }
        .font(.caption.monospaced())
    }

    private var phases: String {
        let t = record.report.timings
        let parts = [("fe", t.frontend), ("ld", t.link), ("pkg", t.package), ("run", t.launch)]
            .map { "\($0.0) \($0.1.map(String.init) ?? "–")" }
        let delta = record.report.footprintDelta.map { " · Δ \(BuildStatusView.delta($0))" } ?? ""
        return parts.joined(separator: " · ") + " ms" + delta
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    let caption: String
    var isWarning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedStringKey(title)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(LocalizedStringKey(value)).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(isWarning ? .orange : .primary)
            Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
