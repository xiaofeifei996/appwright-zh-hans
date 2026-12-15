import EditRunKit
import SwiftUI
import UIKit

/// Explains what exporting does, packages the app, and offers two ways to hand the `.ipa` over: the Open-in menu
/// (the store's file importer takes it from there) or a copy saved to Files. Signing and installing are the store's job (SideStore or AltStore),
/// so nothing here promises an install. The export file stays on disk until the next export or project delete.
struct ExportToStoreSheet: View {
    let app: BuiltApp
    /// The store that installed Appwright, when known: it names the title, buttons and hints.
    var store: SigningStore?
    @State var model: ExportModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var badgeSize: CGFloat = 30

    @State private var handoff: ExportHandoff
    @State private var isSavingToFiles = false
    @State private var presenter = OpenInMenuPresenter()
    @State private var anchor = UIView()

    init(app: BuiltApp, model: ExportModel, store: SigningStore?) {
        self.app = app
        self.store = store
        _model = State(initialValue: model)
        _handoff = State(initialValue: ExportHandoff(store: store))
    }

    private var readyFile: URL? {
        if case .ready(let url) = model.phase { return url }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    preview
                    notes
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                exportControls
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
            .navigationTitle(StoreCopy.exportTitle(store))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) }
            }
            .onDisappear { model.cancel() }
            .sheet(isPresented: $isSavingToFiles) {
                if let readyFile {
                    SaveToFilesPicker(url: readyFile) { saved in
                        isSavingToFiles = false
                        handoff.saveFinished(saved: saved)
                    }
                }
            }
        }
    }

    // MARK: Preview

    private var preview: some View {
        VStack(spacing: 10) {
            AppIconView(icon: app.icon, size: 112)
                .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
            Text(app.name)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("Turn it into a standalone app on this device.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 16)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Export \(app.name)")
    }

    // MARK: Notes

    private var notes: some View {
        VStack(spacing: 12) {
            note(symbol: "arrow.down.app", text: StoreCopy.exportOpenNote(store))
            note(symbol: "square.stack.3d.up", text: StoreCopy.limitsNote(store))
        }
    }

    private func note(symbol: String, text: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
        return layout {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(Color.accentColor)
                .frame(width: badgeSize)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Export

    private var exportControls: some View {
        VStack(spacing: 10) {
            if let readyFile {
                handoffButtons(for: readyFile)
            } else {
                Button { model.export() } label: {
                    HStack(spacing: 8) {
                        if model.isExporting {
                            ProgressView()
                            Text("Exporting…")
                        } else {
                            Label("Export", systemImage: "square.and.arrow.up")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.isExporting)
            }
            if case .failed(let message) = model.phase {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(message)")
            }
        }
    }

    @ViewBuilder
    private func handoffButtons(for file: URL) -> some View {
        Button {
            handoff.openMenuPresented(presenter.present(url: file, name: app.name, from: anchor))
        } label: {
            Label(StoreCopy.openInLabel(store), systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .background(MenuAnchor(view: anchor))
        Button { isSavingToFiles = true } label: {
            Label("Save to Files", systemImage: "folder").frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        if let message = handoff.message {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
