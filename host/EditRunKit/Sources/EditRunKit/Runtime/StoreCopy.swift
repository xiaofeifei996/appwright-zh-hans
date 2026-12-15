import Foundation

/// Every store-dependent string, in one place. A nil store means "unknown": name both stores.
public enum StoreCopy {
    public static func storeName(_ store: SigningStore?) -> String {
        store?.displayName ?? "SideStore or AltStore"
    }

    public static func reinstallHint(_ store: SigningStore?) -> String {
        "Reinstall Appwright from \(storeName(store))"
    }

    public static func shareHint(_ store: SigningStore?) -> String {
        "Open it in Files, then Share → \(storeName(store)), or long-press → Open with \(storeName(store))."
    }

    public static func openFailed(_ store: SigningStore) -> String {
        switch store {
        case .sideStore: "Couldn't open SideStore. Is it installed?"
        case .altStore: "Couldn't open AltStore. Update to the latest AltStore Classic, or import a .p12 file instead."
        }
    }

    public static func importLabel(_ option: CertificateImportOption) -> String {
        switch option {
        case .store(let store): "Import from \(store.displayName)"
        case .file: "Import .p12 File…"
        }
    }

    public static func retryHint(_ option: CertificateImportOption) -> String {
        switch option {
        case .store(let store): "Tap Import from \(store.displayName) again."
        case .file: "Choose the .p12 file again."
        }
    }

    /// Export button label: the detected store, or a neutral one.
    public static func exportLabel(_ store: SigningStore?) -> String {
        store.map { "Export to \($0.displayName)…" } ?? "Export IPA…"
    }

    public static func importCertificateHint(_ store: SigningStore?) -> String {
        "Import one from \(storeName(store)) in Settings."
    }

    /// The pipeline notice's button: starts the detected store's import, or opens the choices.
    public static func noticeImportLabel(_ store: SigningStore?) -> String {
        store.map { importLabel(.store($0)) } ?? "Import Certificate…"
    }

    public static func signatureRejectedHint(_ store: SigningStore?) -> String {
        "The signing certificate was rejected. Import it again from \(storeName(store))."
    }

    public static func runtimeMissingHint(_ store: SigningStore?) -> String {
        "The app runtime is missing. \(reinstallHint(store))."
    }

    public static func exportTitle(_ store: SigningStore?) -> String {
        store.map { "Export to \($0.displayName)" } ?? "Export IPA"
    }

    public static func openInLabel(_ store: SigningStore?) -> String {
        store.map { "Open in \($0.displayName)" } ?? "Open in…"
    }

    public static func exportOpenNote(_ store: SigningStore?) -> String {
        "Open it in \(storeName(store)), or save it to Files and open it from there. \(storeName(store)) signs and installs it. "
            + "The installed app keeps its own data, separate from Appwright, and doesn't get agent screenshots or crash capture."
    }

    public static func limitsNote(_ store: SigningStore?) -> String {
        "It counts toward your \(storeName(store)) app limits."
    }
}
