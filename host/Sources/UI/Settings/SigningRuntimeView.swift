import EditRunKit
import OSLog
import SwiftUI
import UniformTypeIdentifiers

/// A password prompt a screenshot scene opens as if a file had just been chosen.
struct P12PromptDemo: Equatable {
    var fileName: String
    var error: String?
}

/// What the Signing & Runtime screen and its root row show. A value, so screenshot scenes can state each case
/// without a real certificate, extension or store.
struct SigningRuntimeSnapshot: Equatable {
    var hasCertificate: Bool
    var teamId: String?
    var isRuntimeInstalled: Bool
    var isImporting = false
    var importMessage: String?
    /// The store that installed Appwright, when known: it is listed first and named in the copy.
    var installingStore: SigningStore?
    var demoPrompt: P12PromptDemo?
    /// Screenshots of the iOS SDK row start scrolled to the end, where the row is.
    var demoScrollsToEnd = false

    var status: RowStatus { .signing(hasCertificate: hasCertificate, isRuntimeInstalled: isRuntimeInstalled) }
    var importOptions: [CertificateImportOption] { StoreDetector.importOptions(detected: installingStore) }
}

extension RuntimeServices {
    var signingSnapshot: SigningRuntimeSnapshot {
        SigningRuntimeSnapshot(hasCertificate: hasCertificate, teamId: teamId, isRuntimeInstalled: runtime.extensionBundleId != nil,
                               isImporting: isImporting, importMessage: importMessage, installingStore: installingStore)
    }
}

/// The password prompt a screenshot scene opens directly. Real picks go through `IncomingP12Router`, whose
/// presenter waits out the picker's dismissal.
struct PendingP12: Identifiable {
    let id = UUID()
    let name: String
    let data: Data
}

/// Settings → Signing & Runtime: the signing certificate (imported from SideStore, AltStore or a .p12 file) and
/// whether the guest runtime (the LiveProcess extension) is installed.
struct SigningRuntimeView: View {
    let snapshot: SigningRuntimeSnapshot
    let onImportStore: (SigningStore) -> Void
    /// Imports the chosen file; returns the failure to show next to the password field, nil on success.
    let onImportFile: (Data, String) async -> String?

    private static let log = Logger(subsystem: "studio.blackpaw.appwright", category: "p12-import")

    @Environment(SDKLibrary.self) private var sdk
    @Environment(IncomingP12Router.self) private var incomingP12
    @State private var isPickingFile = false
    @State private var pending: PendingP12?
    @State private var promptError: String?
    @State private var fileError: String?

    init(snapshot: SigningRuntimeSnapshot, onImportStore: @escaping (SigningStore) -> Void,
         onImportFile: @escaping (Data, String) async -> String?) {
        self.snapshot = snapshot
        self.onImportStore = onImportStore
        self.onImportFile = onImportFile
        _pending = State(initialValue: snapshot.demoPrompt.map { PendingP12(name: $0.fileName, data: Data()) })
        _promptError = State(initialValue: snapshot.demoPrompt?.error)
    }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                signingSection
                runtimeSection
                sdkSection
            }
            .task {
                guard snapshot.demoScrollsToEnd else { return }
                // A Form lays out lazily: let the rows above settle, or the scroll lands short at large text sizes.
                try? await Task.sleep(for: .milliseconds(500))
                proxy.scrollTo(Self.sdkRowID, anchor: .center)
            }
        }
        .settingsAccessibilityLayout()
        .navigationTitle("Signing & Runtime")
        .navigationBarTitleDisplayMode(.inline)
        .copyingFileImporter(isPresented: $isPickingFile, allowedContentTypes: Self.pickableTypes, onCompletion: fileChosen)
        .sheet(item: $pending, onDismiss: { promptError = nil }) { file in
            P12PasswordSheet(fileName: file.name, initialError: promptError) { password in
                let failure = await onImportFile(file.data, password)
                if failure == nil { pending = nil }
                return failure
            }
        }
    }

    private var signingSection: some View {
        Section {
            LabeledContent("Team ID") {
                Text(teamText).foregroundStyle(snapshot.hasCertificate ? Color.primary : .secondary)
            }
            if let store = snapshot.installingStore {
                LabeledContent("Installed with", value: store.displayName)
            }
            ForEach(snapshot.importOptions, id: \.self) { option in
                Button { start(option) } label: {
                    HStack {
                        Text(StoreCopy.importLabel(option))
                        if snapshot.isImporting {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(snapshot.isImporting)
            }
            if let message = fileError ?? snapshot.importMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Signing")
        } footer: {
            Text("Run signs your app with the certificate you import. It stays in this device's Keychain and is never shared. "
                 + "AltStore PAL can't install Appwright: install AltStore Classic from PAL, then Appwright from Classic.")
        }
    }

    @ViewBuilder private var runtimeSection: some View {
        if snapshot.isRuntimeInstalled {
            Section("Runtime") {
                LabeledContent("App runtime") {
                    Label { Text("Installed") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        .labelStyle(.titleAndIcon)
                }
            }
        } else {
            Section {
                LabeledContent("App runtime") {
                    Label { Text("Missing") } icon: { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red) }
                        .labelStyle(.titleAndIcon)
                }
            } header: {
                Text("Runtime")
            } footer: {
                Text("\(StoreCopy.reinstallHint(snapshot.installingStore)) to add the app runtime.")
            }
        }
    }

    private static let sdkRowID = "sdk"

    /// A .p12 a signer or browser saved can carry no certificate type, so any file is selectable; a file that isn't a
    /// PKCS#12 container is refused with the usual message.
    static let pickableTypes: [UTType] = [.pkcs12, .data]

    private var sdkSection: some View {
        Section {
            NavigationLink(value: SettingsDestination.iosSDK) {
                SettingsRow(icon: .iosSDK, title: "iOS SDKs", status: sdk.rowStatus)
            }
            .id(Self.sdkRowID)
        } header: {
            Text("Building")
        } footer: {
            Text("Appwright builds your apps with Apple's iOS SDKs, which you get from Apple with your Apple ID.")
        }
    }

    private var teamText: String {
        guard snapshot.hasCertificate else { return "Not imported" }
        return snapshot.teamId ?? "Imported"
    }

    private func start(_ option: CertificateImportOption) {
        fileError = nil
        switch option {
        case .store(let store): onImportStore(store)
        case .file: isPickingFile = true
        }
    }

    /// Hands the chosen file to the app-wide router: its presenter asks for the password over whatever is on screen,
    /// after the picker has finished dismissing (a sheet raised from here mid-dismissal is silently dropped).
    private func fileChosen(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            guard (error as? CocoaError)?.code != .userCancelled else { return }
            Self.log.error("file picker failed: \(String(describing: error), privacy: .public)")
            fileError = "Couldn't open the file picker: \(error.localizedDescription)"
        case .success(let url):
            Task { await incomingP12.receive(url) }
        }
    }
}
