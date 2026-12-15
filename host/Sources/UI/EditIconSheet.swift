import EditRunKit
import SwiftUI
import UIKit
import os

/// Picks an app's SF Symbol and tint, with a live preview. Saving hands the icon back; the caller persists it.
struct EditIconSheet: View {
    let appName: String
    let onSave: (AppIcon) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var draft: AppIcon
    @State private var query = ""

    init(appName: String, icon: AppIcon, onSave: @escaping (AppIcon) -> Void) {
        self.appName = appName
        self.onSave = onSave
        _draft = State(initialValue: icon)
    }

    private let symbolColumns = [GridItem(.adaptive(minimum: 52, maximum: 64), spacing: 10)]
    private let tintColumns = [GridItem(.adaptive(minimum: 44, maximum: 52), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    preview
                    tintPalette
                    symbolGrid
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .navigationTitle("Edit Icon")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search symbols")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(draft); dismiss() }.fontWeight(.semibold)
                }
            }
            .task { Self.logUnknownSymbols() }
        }
    }

    private var preview: some View {
        VStack(spacing: 8) {
            AppIconView(icon: draft, size: 96)
            Text(appName).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.top, 12)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Icon preview for \(appName)")
    }

    private var tintPalette: some View {
        LazyVGrid(columns: tintColumns, spacing: 12) {
            ForEach(AppTint.allCases, id: \.self) { tint in
                Button { draft.tint = tint } label: {
                    Circle().fill(tint.color.gradient)
                        .frame(width: 34, height: 34)
                        .overlay {
                            if draft.tint == tint {
                                Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(tint.glyphColor)
                            }
                        }
                        .padding(3)
                        .overlay { Circle().strokeBorder(draft.tint == tint ? Color.primary : .clear, lineWidth: 2) }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tint.displayName)
                .accessibilityAddTraits(draft.tint == tint ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private var symbolGrid: some View {
        let symbols = AppSymbolCatalog.search(query)
        if symbols.isEmpty {
            ContentUnavailableView.search(text: query).frame(maxWidth: .infinity)
        } else {
            LazyVGrid(columns: symbolColumns, spacing: 10) {
                ForEach(symbols, id: \.self) { symbol in
                    Button { draft.symbol = symbol } label: {
                        Image(systemName: symbol)
                            .font(.title3)
                            .frame(width: 52, height: 52)
                            .foregroundStyle(draft.symbol == symbol ? draft.tint.glyphColor : Color.primary)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(draft.symbol == symbol ? AnyShapeStyle(draft.tint.color.gradient)
                                                                 : AnyShapeStyle(Color(.secondarySystemFill)))
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(symbol.replacingOccurrences(of: ".", with: " "))
                    .accessibilityAddTraits(draft.symbol == symbol ? .isSelected : [])
                }
            }
        }
    }

    /// DEBUG only: the catalog is checked against `NSImage` on macOS in unit tests; this is the same check on iOS.
    private static func logUnknownSymbols() {
        #if DEBUG
        let unknown = AppSymbolCatalog.curated.filter { UIImage(systemName: $0) == nil }
        if !unknown.isEmpty {
            Logger(subsystem: "studio.blackpaw.appwright", category: "icons")
                .error("\(unknown.count) curated symbols unknown to this OS: \(unknown.joined(separator: ", "))")
        }
        #endif
    }
}
