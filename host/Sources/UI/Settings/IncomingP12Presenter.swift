import EditRunKit
import SwiftUI
import UIKit

/// Shows a certificate opened from outside (the password prompt, or why it couldn't be read) with UIKit on the topmost
/// view controller. A SwiftUI sheet or alert on the app's root is silently held back while Settings, its own password
/// sheet or the welcome flow is open, which would lose the import; UIKit can present over whatever is on screen, and
/// waits out a transition in the way. Follows `IncomingP12Router` through Observation, like `GuestCoverPresenter`.
@MainActor
final class IncomingP12Presenter {
    static let retryInterval: Duration = .milliseconds(30)

    private enum Shown {
        case password(IncomingP12.ID, PasswordController)
        case notice(UIAlertController)

        var controller: UIViewController {
            switch self {
            case .password(_, let controller): controller
            case .notice(let alert): alert
            }
        }
    }

    private let router: IncomingP12Router
    private let importFile: (Data, String) async -> String?
    private var shown: Shown?
    private var retryTask: Task<Void, Never>?
    private var isObserving = false

    init(router: IncomingP12Router, importFile: @escaping (Data, String) async -> String?) {
        self.router = router
        self.importFile = importFile
    }

    func startObserving() {
        guard !isObserving else { return }
        isObserving = true
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = router.incoming
            _ = router.notice
        } onChange: { [weak self] in
            // Fires before the value changes; sync once it has.
            Task { @MainActor [weak self] in
                self?.sync()
                self?.observe()
            }
        }
    }

    /// Idempotent: moves the screen toward what the router holds, one step at a time.
    private func sync() {
        if let shown, !matches(shown) { return takeDown(shown) }
        guard shown == nil else { return }
        if let file = router.incoming {
            present { top in
                let controller = PasswordController(rootView: P12PasswordSheet(fileName: file.name) { [router, importFile] password in
                    let failure = await importFile(file.data, password)
                    if failure == nil { router.clear(file.id) }
                    return failure
                })
                // Dismissed by the user (swipe, Cancel): drop the bytes. Only this file's: a newer one may be waiting.
                controller.onTakenDown = { [weak self, router, weak controller] in
                    guard let self, let controller, case .password(_, let current)? = self.shown, current === controller else { return }
                    self.shown = nil
                    router.clear(file.id)
                    self.sync()
                }
                top.present(controller, animated: true)
                return .password(file.id, controller)
            }
        } else if let message = router.notice {
            present { top in
                let alert = UIAlertController(title: "Couldn't open certificate", message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .cancel) { [weak self, router] _ in
                    self?.shown = nil
                    router.dismissNotice()
                    self?.sync()
                })
                top.present(alert, animated: true)
                return .notice(alert)
            }
        }
    }

    private func matches(_ shown: Shown) -> Bool {
        switch shown {
        case .password(let id, _): router.incoming?.id == id
        case .notice: router.incoming == nil && router.notice != nil
        }
    }

    /// Replaces what is on screen with what the router now holds (a newer file, or none).
    private func takeDown(_ current: Shown) {
        guard !current.controller.isBeingPresented else { return retry() }
        if case .password(_, let controller) = current { controller.onTakenDown = nil } // our own dismissal
        current.controller.dismiss(animated: false) { [weak self] in
            self?.shown = nil
            self?.sync()
        }
    }

    /// Presents once nothing is mid-transition or in the way, otherwise tries again shortly.
    private func present(_ show: (UIViewController) -> Shown) {
        guard let top = GuestCoverPresenter.topViewController(), top.viewIfLoaded?.window != nil, !top.isBeingPresented,
              !top.isBeingDismissed, !(top is UIAlertController) else { return retry() }
        shown = show(top)
    }

    private func retry() {
        guard retryTask == nil else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: Self.retryInterval)
            guard let self else { return }
            self.retryTask = nil
            self.sync()
        }
    }
}

/// The password prompt. Reports when UIKit takes it down without the presenter asking (swipe down, Cancel).
private final class PasswordController: UIHostingController<P12PasswordSheet> {
    var onTakenDown: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { onTakenDown?() }
    }
}
