// Starter template sources, kept as data: each file is written into a new project verbatim.

extension ProjectTemplate {
    static let listFiles: [(name: String, contents: String)] = [
        ("App.swift", #"""
import SwiftUI
import SwiftData

@main
struct GuestApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
            .modelContainer(for: Item.self)
    }
}
"""#),
        ("Item.swift", #"""
import Foundation
import SwiftData

@Model
final class Item {
    var title: String
    var notes: String
    var createdAt: Date
    var isDone: Bool

    init(title: String, notes: String = "", createdAt: Date = .now, isDone: Bool = false) {
        self.title = title
        self.notes = notes
        self.createdAt = createdAt
        self.isDone = isDone
    }
}
"""#),
        ("ContentView.swift", #"""
import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Item.createdAt, order: .reverse) private var items: [Item]
    @State private var isAdding = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(items) { item in
                    NavigationLink {
                        ItemDetailView(item: item)
                    } label: {
                        ItemRow(item: item)
                    }
                    .swipeActions(edge: .leading) {
                        Button(item.isDone ? "Undo" : "Done", systemImage: "checkmark") { item.isDone.toggle() }
                            .tint(.green)
                    }
                }
                .onDelete(perform: delete)
            }
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView("No Items", systemImage: "list.bullet",
                                           description: Text("Tap the plus button to add your first item."))
                }
            }
            .navigationTitle("Items")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { if !items.isEmpty { EditButton() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Item", systemImage: "plus") { isAdding = true }
                }
            }
            .sheet(isPresented: $isAdding) {
                ItemEditor(title: "New Item", initialTitle: "", initialNotes: "") { title, notes in
                    modelContext.insert(Item(title: title, notes: notes))
                }
            }
        }
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets { modelContext.delete(items[index]) }
    }
}

private struct ItemRow: View {
    let item: Item

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .strikethrough(item.isDone)
                .foregroundStyle(item.isDone ? .secondary : .primary)
            if !item.notes.isEmpty {
                Text(item.notes)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

#Preview {
    ContentView().modelContainer(for: Item.self, inMemory: true)
}
"""#),
        ("ItemDetailView.swift", #"""
import SwiftUI

/// One item, with its notes and an Edit button that opens the same sheet as Add.
struct ItemDetailView: View {
    @Bindable var item: Item
    @State private var isEditing = false

    var body: some View {
        List {
            Section("Notes") {
                Text(item.notes.isEmpty ? "No notes" : item.notes)
                    .foregroundStyle(item.notes.isEmpty ? .secondary : .primary)
            }
            Section {
                Toggle("Done", isOn: $item.isDone)
            }
            Section {
                LabeledContent("Added", value: item.createdAt.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Edit") { isEditing = true }
        }
        .sheet(isPresented: $isEditing) {
            ItemEditor(title: "Edit Item", initialTitle: item.title, initialNotes: item.notes) { title, notes in
                item.title = title
                item.notes = notes
            }
        }
    }
}

/// The form for adding or editing an item. Save stays off until there is a title.
struct ItemEditor: View {
    let title: String
    let onSave: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var itemTitle: String
    @State private var notes: String

    init(title: String, initialTitle: String, initialNotes: String, onSave: @escaping (String, String) -> Void) {
        self.title = title
        self.onSave = onSave
        _itemTitle = State(initialValue: initialTitle)
        _notes = State(initialValue: initialNotes)
    }

    private var trimmedTitle: String { itemTitle.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $itemTitle)
                TextField("Notes", text: $notes, axis: .vertical)
                    .lineLimit(3...8)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(trimmedTitle, notes)
                        dismiss()
                    }
                    .disabled(trimmedTitle.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
"""#),
    ]
}
