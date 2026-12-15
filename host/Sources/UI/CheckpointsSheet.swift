import EditRunKit
import SwiftUI

/// The project's checkpoints: one before every agent request, plus the ones the user saves. Restoring one puts the
/// files, assets and packages back (after saving the current state, so a restore can be undone). Locked while an
/// agent request runs, like every other change to the project.
struct CheckpointsSheet: View {
    let session: AgentChatSession
    let isLocked: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var checkpoints: [Checkpoint] = []
    @State private var differing: [Int: Int] = [:]
    @State private var isNaming = false
    @State private var name = ""
    @State private var pendingRestore: Checkpoint?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isLocked { lockedBanner }
                content
            }
            .navigationTitle("Checkpoints")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Save Checkpoint", systemImage: "plus") { name = ""; isNaming = true }
                        .disabled(isLocked)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Save Checkpoint", isPresented: $isNaming) {
                TextField("Name (optional)", text: $name)
                Button("Save") { if session.saveCheckpoint(name: name) { reload() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Saves the files, assets and packages as they are now.")
            }
            .confirmationDialog(restoreTitle, isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
                                titleVisibility: .visible, presenting: pendingRestore) { checkpoint in
                Button("Restore") { if session.restore(checkpoint) { reload() } }
            } message: { _ in
                Text("The current state is saved first, so you can restore it again.")
            }
        }
        .onAppear(perform: reload)
        .onChange(of: isLocked) { _, locked in if !locked { reload() } }
    }

    private var restoreTitle: String { pendingRestore.map { "Restore “\($0.title)”?" } ?? "Restore?" }

    private func reload() {
        checkpoints = session.checkpoints()
        differing = Dictionary(uniqueKeysWithValues: checkpoints.compactMap { c in session.diffCount(of: c).map { (c.id, $0) } })
    }

    private var lockedBanner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "lock.fill")
            Text("The agent is working. Checkpoints are locked until it finishes.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var content: some View {
        if checkpoints.isEmpty {
            ContentUnavailableView("No Checkpoints", systemImage: "clock.arrow.circlepath",
                                   description: Text("One is saved before every agent request. Save your own with the + button."))
        } else {
            List {
                if let error = session.lastError { Text(error).font(.footnote).foregroundStyle(.red) }
                ForEach(checkpoints) { checkpoint in row(checkpoint) }
            }
            .listStyle(.insetGrouped)
        }
    }

    private func row(_ checkpoint: Checkpoint) -> some View {
        Button { pendingRestore = checkpoint } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: Self.symbol(checkpoint.meta.kind))
                    .foregroundStyle(.tint)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(checkpoint.title).foregroundStyle(.primary)
                    Text(detail(checkpoint)).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLocked)
        .swipeActions {
            if checkpoint.meta.kind == .manual {
                Button("Delete", systemImage: "trash", role: .destructive) { session.deleteCheckpoint(checkpoint); reload() }
                    .disabled(isLocked)
            }
        }
        .accessibilityHint("Restores the project to this checkpoint")
    }

    private func detail(_ checkpoint: Checkpoint) -> String {
        let when = checkpoint.meta.date.formatted(date: .abbreviated, time: .shortened)
        let kind = Self.kindName(checkpoint.meta.kind)
        guard let count = differing[checkpoint.id] else { return "\(kind) · \(when)" }
        let files = count == 0 ? "same as now" : count == 1 ? "1 file differs" : "\(count) files differ"
        return "\(kind) · \(when) · \(files)"
    }

    private static func symbol(_ kind: CheckpointKind) -> String {
        switch kind {
        case .agent: "sparkles"
        case .manual: "bookmark.fill"
        case .beforeRestore: "arrow.uturn.backward"
        }
    }

    private static func kindName(_ kind: CheckpointKind) -> String {
        switch kind {
        case .agent: "Before agent request"
        case .manual: "Saved"
        case .beforeRestore: "Before restore"
        }
    }
}
