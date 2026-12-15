import SwiftUI
import UIKit

/// Presents the "Open in…" menu for a file through UIDocumentInteractionController, which hands the store (SideStore or
/// AltStore, whichever the user picks) the file URL the way its file importer expects. Unlike the share sheet, it opens
/// the store's `.ipa` import reliably.
@MainActor
final class OpenInMenuPresenter: NSObject, UIDocumentInteractionControllerDelegate {
    private var controller: UIDocumentInteractionController?
    /// True from willBeginSending until didEndSending: the menu dismisses first, but the hand-off still needs the controller.
    private var isSending = false

    /// Returns whether a menu was shown. The controller is retained until the menu goes away.
    func present(url: URL, name: String, from view: UIView) -> Bool {
        let controller = UIDocumentInteractionController(url: url)
        controller.uti = "com.apple.itunes.ipa"
        controller.name = name
        controller.delegate = self
        self.controller = controller
        isSending = false
        let shown = controller.presentOpenInMenu(from: view.bounds, in: view, animated: true)
        if !shown { self.controller = nil }
        return shown
    }

    nonisolated func documentInteractionController(_ controller: UIDocumentInteractionController,
                                                   willBeginSendingToApplication application: String?) {
        Task { @MainActor in self.isSending = true }
    }

    nonisolated func documentInteractionControllerDidDismissOpenInMenu(_ controller: UIDocumentInteractionController) {
        Task { @MainActor in if !self.isSending { self.controller = nil } }
    }

    nonisolated func documentInteractionController(_ controller: UIDocumentInteractionController,
                                                   didEndSendingToApplication application: String?) {
        Task { @MainActor in
            self.controller = nil
            self.isSending = false
        }
    }
}

/// Puts `view` behind a SwiftUI button so the Open-in menu can anchor to it.
struct MenuAnchor: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> UIView { view }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// Save-a-copy picker for the exported file.
struct SaveToFilesPicker: UIViewControllerRepresentable {
    let url: URL
    let onFinish: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onFinish: (Bool) -> Void
        init(onFinish: @escaping (Bool) -> Void) { self.onFinish = onFinish }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onFinish(true) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onFinish(false) }
    }
}
