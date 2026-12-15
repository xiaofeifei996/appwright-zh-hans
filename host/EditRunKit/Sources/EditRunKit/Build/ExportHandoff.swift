import Foundation

/// The one-line message under the export sheet's "Open in…" / "Save to Files" buttons.
public struct ExportHandoff: Equatable, Sendable {
    public static let noAppMessage = "No app can open this file. Use Save to Files instead."

    public private(set) var message: String?
    private let store: SigningStore?

    /// `store` is the store that installed Appwright, when known; it names the Share target in the saved hint.
    public init(store: SigningStore? = nil) {
        self.store = store
    }

    /// `presentOpenInMenu` returned `presented`; false means no installed app takes the file.
    public mutating func openMenuPresented(_ presented: Bool) {
        message = presented ? nil : Self.noAppMessage
    }

    public mutating func saveFinished(saved: Bool) {
        message = saved ? StoreCopy.shareHint(store) : nil
    }
}
