import EditRunKit
import SwiftUI

/// This project's chats: the current one pinned on top, the archived ones below, newest first. Tap an archived chat
/// to reopen it and keep going, swipe to delete it, long-press to rename. Presented from the chat sheet's ⋯ menu.
struct AgentChatList: View {
    let session: AgentChatSession
    /// Relative dates are computed against this, so screenshots can pin it.
    var now: @MainActor () -> Date = Date.init

    @Environment(\.dismiss) private var dismiss
    @State private var renaming: AgentChatSession.ChatEntry?
    @State private var renameDraft = ""
    @State private var deleting: AgentChatSession.ChatEntry?

    private var current: [AgentChatSession.ChatEntry] { session.chats.filter(\.isCurrent) }
    private var archived: [AgentChatSession.ChatEntry] { session.chats.filter { !$0.isCurrent } }

    var body: some View {
        Group {
            if session.chats.isEmpty { emptyState } else { list }
        }
        .navigationTitle("Chats")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { SheetCloseButton() } }
        .alert("Rename Chat", isPresented: isRenaming, presenting: renaming) { entry in
            TextField("Title", text: $renameDraft)
            Button("Cancel", role: .cancel) {}
            Button("Save") { session.renameChat(entry.id, renameDraft) }
        }
        .confirmationDialog("Delete This Chat?", isPresented: isDeleting, titleVisibility: .visible, presenting: deleting) { entry in
            Button("Delete Chat", role: .destructive) { session.deleteChat(entry.id) }
        } message: { _ in
            Text("Its conversation and undo history are removed. Your files stay as they are.")
        }
        .task { await openDemoPanelIfAsked() }
        .onAppear { session.refreshChats() }
    }

    private var list: some View {
        List {
            if !current.isEmpty {
                Section("Current") { ForEach(current) { row($0) } }
            }
            if !archived.isEmpty {
                Section("Earlier") { ForEach(archived) { row($0) } }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var emptyState: some View {
        ContentUnavailableView("No Chats Yet", systemImage: "bubble.left.and.text.bubble.right",
                               description: Text("Chats you start in this project are kept here."))
    }

    private func row(_ entry: AgentChatSession.ChatEntry) -> some View {
        Button {
            if !entry.isCurrent { session.reopen(entry.id) }
            dismiss()
        } label: {
            AgentChatRow(meta: entry.meta, isCurrent: entry.isCurrent, now: now())
        }
        .buttonStyle(.plain)
        .disabled(!entry.isCurrent && !session.canSwitchChats)
        .contextMenu {
            Button("Rename", systemImage: "pencil") { beginRename(entry) }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !entry.isCurrent {
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = entry }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button("Rename", systemImage: "pencil") { beginRename(entry) }.tint(.indigo)
        }
    }

    private func beginRename(_ entry: AgentChatSession.ChatEntry) {
        renameDraft = entry.meta.title ?? ""
        renaming = entry
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    /// `-ui-demo agent-chats-rename|agent-chats-delete`: open that panel on the first archived chat, for the screenshot.
    private func openDemoPanelIfAsked() async {
        let arguments = DebugLaunch.arguments
        guard let target = archived.first else { return }
        if arguments.contains("agent-chats-rename") {
            try? await Task.sleep(for: .milliseconds(500))
            beginRename(target)
        } else if arguments.contains("agent-chats-delete") {
            try? await Task.sleep(for: .milliseconds(500))
            deleting = target
        }
    }
}

private struct AgentChatRow: View {
    let meta: AgentChatMeta
    let isCurrent: Bool
    let now: Date

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(meta.title ?? ChatTitle.untitled)
                    .font(.body.weight(.medium))
                    .foregroundStyle(meta.title == nil ? .secondary : .primary)
                    .lineLimit(2)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if isCurrent {
                Text("Current")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.tint.opacity(0.14), in: Capsule())
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private var detail: String {
        let count = meta.requestCount == 0 ? "Interrupted"
            : "\(meta.requestCount) \(meta.requestCount == 1 ? "request" : "requests")"
        return "\(count) · \(Self.relative(meta.updatedAt, now: now))"
    }

    static func relative(_ date: Date, now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
