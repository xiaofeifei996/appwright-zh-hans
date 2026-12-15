import EditRunKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Signing & Runtime → iOS SDKs: every version this Appwright can build with, its state, and which one new
/// projects use. A row opens that version's screen (`SDKVersionView`) to download, pause, delete and so on.
struct IOSSDKView: View {
    @Environment(SDKLibrary.self) private var library

    var body: some View {
        @Bindable var library = library
        Form {
            Section {
                ForEach(library.entries) { entry in
                    NavigationLink(value: SettingsDestination.iosSDKVersion(entry.pin.sdkVersion)) {
                        SDKVersionRow(entry: entry, isDefault: entry.pin.sdkVersion == library.defaultVersion)
                    }
                    .swipeActions(edge: .leading) { makeDefaultButton(entry) }
                    .contextMenu { contextActions(entry) }
                }
            } footer: {
                Text("New projects use the default. A project keeps the SDK it was created with until you change it in its Build Settings.")
            }
            Section {
                Button(action: library.chooseFile) { Label("Import from a Mac", systemImage: "laptopcomputer.and.arrow.down") }
            } footer: {
                Text("On a Mac with Xcode, run make-sdk-slice.py with --zip, then choose the zip here. It installs the iOS version it was made from.")
            }
        }
        .settingsAccessibilityLayout()
        .navigationTitle("iOS SDKs")
        .navigationBarTitleDisplayMode(.inline)
        .sdkPrompts()
    }

    @ViewBuilder private func makeDefaultButton(_ entry: SDKLibrary.Entry) -> some View {
        if entry.model.isInstalled, entry.pin.sdkVersion != library.defaultVersion {
            Button("Make default", systemImage: "checkmark.circle") { try? library.makeDefault(entry.pin.sdkVersion) }
                .tint(.accentColor)
        }
    }

    @ViewBuilder private func contextActions(_ entry: SDKLibrary.Entry) -> some View {
        makeDefaultButton(entry)
        if case .missing = entry.model.phase {
            Button("Download", systemImage: "arrow.down.circle") { library.download(entry.pin.sdkVersion) }
        }
    }
}

/// One version in the list: its name, a checkmark when it's the default, and its state.
private struct SDKVersionRow: View {
    let entry: SDKLibrary.Entry
    let isDefault: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    /// The title already says the version, so an installed row shows its size instead of repeating it.
    private var status: RowStatus {
        if case let .installed(_, bytes) = entry.model.phase { return RowStatus(text: bytes > 0 ? SDKSizes.text(bytes) : "Installed") }
        return entry.model.rowStatus
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                  : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Label { Text("iOS \(entry.pin.sdkVersion)") } icon: { SettingsIconTile(icon: .iosSDK) }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                RowStatusView(status: status)
                if isDefault {
                    Label("Default", systemImage: "checkmark").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isDefault ? "Default" : "")
    }
}

/// The sign-in sheet and the slice-zip picker, which every SDK screen can raise. Applied once per visible stack, by
/// the screen that sits at its root.
struct SDKPrompts: ViewModifier {
    @Environment(SDKLibrary.self) private var library

    func body(content: Content) -> some View {
        @Bindable var library = library
        content
            .sheet(isPresented: $library.isSigningIn, onDismiss: library.cancelSignIn) {
                if let url = library.signInVersion.flatMap(library.entry)?.model.sizes?.signInURL {
                    AppleSignInSheet(url: url, onSignedIn: library.signedIn)
                }
            }
            .copyingFileImporter(isPresented: $library.isChoosingFile, allowedContentTypes: [.zip], onCompletion: library.importChosen)
            .alert("Couldn't Import", isPresented: Binding(get: { library.importProblem != nil }, set: { if !$0 { library.dismissImportProblem() } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(library.importProblem.map { "\($0.title). \($0.message)" } ?? "")
            }
    }
}

extension View {
    func sdkPrompts() -> some View { modifier(SDKPrompts()) }
}
