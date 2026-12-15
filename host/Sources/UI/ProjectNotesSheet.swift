import EditRunKit
import SwiftUI

/// The project's notes for the agent (`agent/notes.md`): read here, edited by hand, or cleared. The agent keeps them
/// up to date with `update_notes`; every request starts with them. Locked while an agent request runs, like every other
/// change to the project.
struct ProjectNotesSheet: View {
    let notes: ProjectNotes
    let isLocked: Bool

    @State private var saved: String?
    @State private var draft = ""
    @State private var isEditing = false
    @State private var isConfirmingClear = false
    @State private var errorMessage: String?

    private var draftBytes: Int { draft.utf8.count }
    private var isOverCap: Bool { draftBytes > ProjectNotes.maxBytes }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isLocked { lockedBanner }
                if isEditing { editor } else { reader }
            }
            .safeAreaInset(edge: .bottom) { if !isEditing && saved != nil { clearBar } }
            .navigationTitle("Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .confirmationDialog("Clear the notes?", isPresented: $isConfirmingClear, titleVisibility: .visible) {
                Button("Clear Notes", role: .destructive, action: clear)
            } message: {
                Text("The agent will start its next request without them.")
            }
            .alert("Couldn't Save Notes", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onAppear { reload() }
        // The agent may rewrite the notes while this sheet is open: show what it wrote once it finishes.
        .onChange(of: isLocked) { _, locked in if !locked && !isEditing { reload() } }
    }

    private var lockedBanner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "lock.fill")
            Text("The agent is working. Notes are locked until it finishes.")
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

    private var clearBar: some View {
        Button("Clear Notes", systemImage: "trash", role: .destructive) { isConfirmingClear = true }
            .buttonStyle(.bordered)
            .disabled(isLocked)
            .frame(maxWidth: .infinity)
            .padding()
            .background(.bar)
    }

    @ViewBuilder private var reader: some View {
        if let saved {
            ScrollView {
                Text(saved)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .textSelection(.enabled)
            }
        } else {
            ContentUnavailableView("No Notes", systemImage: "note.text",
                                   description: Text("The agent keeps notes here: what the app is for and what you decided. You can add your own."))
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            TextEditor(text: $draft)
                .font(.body)
                .padding(.horizontal, 12)
                .scrollContentBackground(.hidden)
                .accessibilityLabel("Notes")
            HStack {
                Text("\(draftBytes.formatted()) of \(ProjectNotes.maxBytes.formatted()) bytes")
                    .foregroundStyle(isOverCap ? Color.red : Color.secondary)
                Spacer()
            }
            .font(.footnote.monospacedDigit())
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if isEditing {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { isEditing = false } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save).disabled(isOverCap)
            }
        } else {
            ToolbarItem(placement: .cancellationAction) { SheetCloseButton() }
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { draft = saved ?? ""; isEditing = true }.disabled(isLocked)
            }
        }
    }

    private func reload() { saved = notes.read() }

    private func save() {
        do {
            try notes.write(draft)
            reload()
            isEditing = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func clear() {
        do {
            try notes.clear()
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
