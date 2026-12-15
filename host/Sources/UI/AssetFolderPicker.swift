import EditRunKit
import SwiftUI

/// Move to…: the top level and every folder the item can go into (not itself, not inside itself, not past four levels).
/// Tapping one moves the item and closes the sheet.
struct AssetFolderPicker: View {
    let itemName: String
    let destinations: [String]
    let canMoveToRoot: Bool
    let onPick: (String?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Move to") {
                    if canMoveToRoot { row("Assets", subtitle: "Top level", path: nil) }
                    ForEach(destinations, id: \.self) { path in
                        row(AssetTree.lastComponent(path), subtitle: nil, path: path)
                    }
                }
            }
            .overlay {
                if !canMoveToRoot && destinations.isEmpty {
                    ContentUnavailableView("No Other Folders", systemImage: "folder",
                                           description: Text("Create a folder first, then move \u{201C}\(itemName)\u{201D} into it."))
                }
            }
            .navigationTitle("Move \u{201C}\(itemName)\u{201D}")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ title: String, subtitle: String?, path: String?) -> some View {
        Button {
            dismiss()
            onPick(path)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if let subtitle { Text(subtitle).font(.footnote).foregroundStyle(.secondary) }
                }
            } icon: {
                Image(systemName: "folder.fill").foregroundStyle(.tint)
            }
            .padding(.leading, CGFloat(depth(of: path)) * 20)
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(path ?? "Top level")
    }

    private func depth(of path: String?) -> Int { path.map { $0.split(separator: "/").count - 1 } ?? 0 }
}
