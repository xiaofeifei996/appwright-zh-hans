import EditRunKit
import os
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Why a pick couldn't start: there was no screen to present the picker on.
enum CopyingFileImporterError: LocalizedError {
    case noPresenter

    var errorDescription: String? { "There was no screen to show the file picker on." }
}

extension View {
    /// A file picker that hands back a local copy of the chosen file (`asCopy: true`) instead of a security-scoped
    /// link. SwiftUI's `.fileImporter` returns links, and on sideloaded installs re-signed by KSign, Feather and
    /// similar the picker opens but won't select a file. The copy lands in tmp: whoever reads it deletes it
    /// (`PickedCopy.discard`). Cancelling calls nothing. The result is delivered only after the picker has finished
    /// dismissing, so a sheet raised from the handler isn't dropped mid-transition.
    func copyingFileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType],
                             onCompletion: @escaping (Result<URL, Error>) -> Void) -> some View {
        modifier(CopyingFileImporter(isPresented: isPresented, allowedContentTypes: allowedContentTypes,
                                     allowsMultipleSelection: false) { result in
            onCompletion(result.flatMap { urls in urls.first.map { .success($0) } ?? .failure(CocoaError(.fileNoSuchFile)) })
        })
    }

    /// The multi-selection form: one result carrying every chosen copy.
    func copyingFileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType], allowsMultipleSelection: Bool,
                             onCompletion: @escaping (Result<[URL], Error>) -> Void) -> some View {
        modifier(CopyingFileImporter(isPresented: isPresented, allowedContentTypes: allowedContentTypes,
                                     allowsMultipleSelection: allowsMultipleSelection, onCompletion: onCompletion))
    }
}

struct CopyingFileImporter: ViewModifier {
    @Binding var isPresented: Bool
    let allowedContentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onCompletion: (Result<[URL], Error>) -> Void

    func body(content: Content) -> some View {
        content.background {
            CopyingFilePicker(isPresented: $isPresented, allowedContentTypes: allowedContentTypes,
                              allowsMultipleSelection: allowsMultipleSelection, onCompletion: onCompletion)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

/// A picker whose `viewDidDisappear` reports that dismissal has finished.
private final class CopyingDocumentPicker: UIDocumentPickerViewController {
    var onDidAppear: (() -> Void)?
    var onDidDisappear: (() -> Void)?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onDidAppear?()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Only a real dismissal: a sheet presented over the picker also disappears it for a moment.
        if isBeingDismissed || presentingViewController == nil { onDidDisappear?() }
    }
}

private struct CopyingFilePicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let allowedContentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onCompletion: (Result<[URL], Error>) -> Void

    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        context.coordinator.parent = self
        context.coordinator.host = host
        context.coordinator.sync()
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        /// The wait for a transition in the way: the Files menu item or a sheet may still be closing.
        static let retryInterval: Duration = .milliseconds(30)
        static let maxRetries = 100
        /// How long a picker that is gone and has reported nothing is waited for before its button is freed. A copy
        /// that finishes later is still delivered.
        static let defaultGracePeriod: Duration = .seconds(3)
        /// How long a presented picker may take to appear before it counts as refused. UIKit can defer a
        /// presentation behind a transition, so this is generous.
        static let defaultPresentationTimeout: Duration = .seconds(5)
        private static let log = Logger(subsystem: "studio.blackpaw.appwright", category: "file-picker")

        var parent: CopyingFilePicker
        weak var host: UIViewController?
        private let gracePeriod: Duration
        private let presentationTimeout: Duration
        private var picker: CopyingDocumentPicker?
        private var delivery = PickDelivery()
        private var retry: Task<Void, Never>?
        private var grace: Task<Void, Never>?
        private var hasAppeared = false
        /// False once the binding was released: a pick that arrives late is delivered without touching it.
        private var isBindingOpen = false

        init(parent: CopyingFilePicker, gracePeriod: Duration = Coordinator.defaultGracePeriod,
             presentationTimeout: Duration = Coordinator.defaultPresentationTimeout) {
            self.parent = parent
            self.gracePeriod = gracePeriod
            self.presentationTimeout = presentationTimeout
        }

        func sync() {
            if parent.isPresented {
                // A picker that was released by the grace period may still be copying; a new one replaces it.
                guard retry == nil, picker == nil || !isBindingOpen else { return }
                retry = Task { [weak self] in await self?.presentWhenReady() }
            } else if let picker, picker.presentingViewController != nil {
                apply(delivery.cancelled())
                picker.dismiss(animated: true)
            } else {
                retry?.cancel()
                retry = nil
            }
        }

        private func presentWhenReady() async {
            for _ in 0..<Self.maxRetries {
                if Task.isCancelled { return }
                if let top = Self.presenter(from: host) {
                    retry = nil
                    return show(on: top)
                }
                try? await Task.sleep(for: Self.retryInterval)
            }
            retry = nil
            fail("no view controller to present the file picker on")
        }

        private func show(on top: UIViewController) {
            let picker = CopyingDocumentPicker(forOpeningContentTypes: parent.allowedContentTypes, asCopy: true)
            picker.allowsMultipleSelection = parent.allowsMultipleSelection
            picker.delegate = self
            picker.onDidAppear = { [weak self, weak picker] in
                guard let self, let picker, picker === self.picker else { return }
                self.hasAppeared = true
            }
            picker.onDidDisappear = { [weak self, weak picker] in
                guard let self, let picker, picker === self.picker else { return }
                self.apply(self.delivery.dismissed())
            }
            grace?.cancel()
            self.picker = picker
            delivery = PickDelivery()
            isBindingOpen = true
            hasAppeared = false
            top.present(picker, animated: true)
            picker.presentationController?.delegate = self
            // UIKit drops a present(_:) it can't honour without saying so; the button would stay dead.
            Task { @MainActor [weak self, weak picker, presentationTimeout] in
                try? await Task.sleep(for: presentationTimeout)
                guard let self, let picker, picker === self.picker, !self.hasAppeared, self.isBindingOpen else { return }
                self.fail("the file picker never appeared")
            }
        }

        private func fail(_ reason: String) {
            Self.log.error("\(reason, privacy: .public)")
            grace?.cancel()
            picker = nil
            isBindingOpen = false
            parent.isPresented = false
            parent.onCompletion(.failure(CopyingFileImporterError.noPresenter))
        }

        /// The topmost view controller that is settled enough to present from, or nil to try again shortly.
        static func presenter(from host: UIViewController?) -> UIViewController? {
            guard var top = host?.view.window?.rootViewController else { return nil }
            while let next = top.presentedViewController { top = next }
            let isSettled = !top.isBeingPresented && !top.isBeingDismissed && !top.isMovingToParent
            return isSettled ? top : nil
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard controller === picker else { return }
            apply(delivery.picked(urls))
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard controller === picker else { return }
            apply(delivery.cancelled())
        }

        /// A swipe-down dismissal reports nothing else.
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            guard presentationController.presentedViewController === picker else { return }
            apply(delivery.cancelled())
        }

        private func closeBinding() {
            guard isBindingOpen else { return }
            isBindingOpen = false
            parent.isPresented = false
        }

        private func apply(_ action: PickDelivery.Action?) {
            switch action {
            case .startGrace:
                grace = Task { [weak self, gracePeriod] in
                    try? await Task.sleep(for: gracePeriod)
                    guard !Task.isCancelled, let self else { return }
                    guard case .finish? = self.delivery.graceElapsed() else { return }
                    // Nothing reported: free the button but keep the picker, in case its copy finishes late.
                    self.closeBinding()
                }
            case .finish(let urls):
                grace?.cancel()
                closeBinding()
                picker = nil
                guard !urls.isEmpty else { return }
                parent.onCompletion(.success(urls))
            case nil:
                break
            }
        }
    }
}
