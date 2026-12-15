import EditRunKit
import os
import SwiftUI

extension View {
    /// Presents the running guest full screen over everything on screen, with a floating Back / Stop / Rebuild
    /// capsule. Apply it once, at the app's root. Rebuild rebuilds the running project.
    func guestPresentation(_ launcher: GuestLauncher, store: ProjectStore, builder: any ProjectBuilding) -> some View {
        modifier(GuestPresentation(launcher: launcher, store: store, builder: builder))
    }
}

private struct GuestPresentation: ViewModifier {
    let launcher: GuestLauncher
    let store: ProjectStore
    let builder: any ProjectBuilding
    @State private var presenter: GuestCoverPresenter

    init(launcher: GuestLauncher, store: ProjectStore, builder: any ProjectBuilding) {
        self.launcher = launcher
        self.store = store
        self.builder = builder
        _presenter = State(initialValue: GuestCoverPresenter(launcher: launcher))
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: launcher.isShowingGuest, initial: true) { presenter.sync() }
            .onAppear {
                presenter.startObserving()
                launcher.rebuild = { [launcher, store, builder] in Self.rebuild(launcher, store, builder) }
                launcher.onLaunched = { [store] id in
                    do { try store.saveLastLaunch(id, at: Date()) } catch {
                        Logger(subsystem: "studio.blackpaw.appwright", category: "launcher")
                            .error("couldn't save last launch: \(error.localizedDescription)")
                    }
                }
            }
    }

    /// Hides the guest and builds the running project again; the launch terminates the old guest first.
    @MainActor
    private static func rebuild(_ launcher: GuestLauncher, _ store: ProjectStore, _ builder: any ProjectBuilding) {
        guard let id = launcher.runningProjectID, let project = try? store.load(id), builder.canBuild else { return }
        launcher.back()
        Task { _ = await builder.build(project, onPhase: { _ in }) }
    }
}

/// Presents the guest cover with UIKit on the topmost view controller. SwiftUI's `fullScreenCover` is refused
/// while a sheet is open (Status, Settings, the agent chat), which left a launched guest unreachable; UIKit can
/// present over whatever is on screen. Keeps the cover in step with `launcher.isShowingGuest`.
@MainActor
final class GuestCoverPresenter {
    static let retryInterval: Duration = .milliseconds(30)
    /// A present or dismiss that hasn't reported back by now is treated as failed, so one lost completion can't
    /// stall the presenter for good.
    static let transitionTimeout: Duration = .seconds(2)

    private let launcher: GuestLauncher
    private var cover: GuestCoverController?
    private var isTransitioning = false
    /// Bumped per transition, so a stale watchdog does nothing.
    private var transition = 0
    private var retryTask: Task<Void, Never>?

    private var isObserving = false

    init(launcher: GuestLauncher) { self.launcher = launcher }

    /// Follows `launcher.isShowingGuest` through Observation, not through a view's `onChange`: while the cover is up
    /// the root view is off screen, and a `TabView` root doesn't process SwiftUI updates then, so a Back would never
    /// reach `sync` and the cover would stay.
    func startObserving() {
        guard !isObserving else { return }
        isObserving = true
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = launcher.isShowingGuest
        } onChange: { [weak self] in
            // Fires before the value changes; sync once it has.
            Task { @MainActor [weak self] in
                self?.sync()
                self?.observe()
            }
        }
    }

    /// Idempotent: moves the screen toward what the launcher wants, one transition at a time.
    func sync() {
        guard !isTransitioning else { return }
        switch (launcher.isShowingGuest, cover) {
        case (true, nil): present()
        case (false, let cover?): dismiss(cover)
        default: break
        }
    }

    private func present() {
        // Wait out anything in the way (an alert, a sheet opening or closing) for as long as the launcher wants the
        // guest shown: giving up would leave a guest nobody can reach.
        guard let top = Self.topViewController(), top.viewIfLoaded?.window != nil, !top.isBeingPresented,
              !top.isBeingDismissed, !(top is UIAlertController) else { return retry() }
        let cover = GuestCoverController(rootView: GuestSceneCover(launcher: launcher))
        cover.modalPresentationStyle = .fullScreen
        cover.isModalInPresentation = true
        cover.view.backgroundColor = .black
        // UIKit takes the cover down with the sheet it was presented from; forget it so Show app can present again.
        cover.onTakenDown = { [weak self, weak cover] in
            guard let self, let cover, self.cover === cover else { return }
            self.cover = nil
            self.finishTransition()
            self.sync()
        }
        self.cover = cover
        let token = beginTransition()
        top.present(cover, animated: true) { [weak self] in
            guard let self, self.transition == token else { return }
            self.finishTransition()
            self.sync()
        }
        watchdog(token)
    }

    private func dismiss(_ cover: GuestCoverController) {
        guard !cover.isBeingPresented else { return retry() }
        cover.onTakenDown = nil // our own dismissal
        let token = beginTransition()
        cover.dismiss(animated: true) { [weak self] in
            guard let self, self.transition == token else { return }
            self.cover = nil
            self.finishTransition()
            self.sync()
        }
        watchdog(token)
    }

    private func beginTransition() -> Int {
        isTransitioning = true
        transition += 1
        return transition
    }

    private func finishTransition() {
        isTransitioning = false
        transition += 1
    }

    /// If `present`/`dismiss` never calls back (UIKit refused it silently), recover from what is really on screen.
    private func watchdog(_ token: Int) {
        Task { [weak self] in
            try? await Task.sleep(for: Self.transitionTimeout)
            guard let self, self.transition == token else { return }
            if self.cover?.presentingViewController == nil { self.cover = nil }
            self.finishTransition()
            self.sync()
        }
    }

    /// Tries again shortly; `sync` stops when the screen matches the launcher.
    private func retry() {
        guard retryTask == nil else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: Self.retryInterval)
            guard let self else { return }
            self.retryTask = nil
            self.sync()
        }
    }

    static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

/// The guest cover. Reports when UIKit takes it down without the presenter asking (its host sheet was dismissed).
final class GuestCoverController: UIHostingController<GuestSceneCover> {
    var onTakenDown: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Covered by an alert or similar: still presented, not taken down.
        if isBeingDismissed || presentingViewController == nil { onTakenDown?() }
    }
}

/// The guest's scene, full screen, under a floating capsule. While the agent checks the app, its banner replaces the
/// capsule and a scrim takes every touch on the guest; Stop Check ends the check like Back.
struct GuestSceneCover: View {
    let launcher: GuestLauncher
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var check: AgentCheckPresentation? { launcher.agentCheck }
    private var blocksTouches: Bool { check?.blocksTouches == true }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if let controller = launcher.guestController {
                GuestContainer(guest: controller).ignoresSafeArea()
                    .accessibilityHidden(blocksTouches)
            }
            if blocksTouches {
                AgentCheckScrim().transition(.opacity)
            }
            if let check {
                AgentCheckBanner(check: check, onStop: launcher.back)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            } else {
                GuestCapsule(onBack: launcher.back, onStop: launcher.stop, onRebuild: launcher.requestRebuild,
                             screenshot: .init(isOffered: launcher.canShootScreen, isCapturing: launcher.isCapturingShot,
                                               error: launcher.shotError, lingers: launcher.shotErrorLingers,
                                               take: { Task { await launcher.shootScreenForAgent() } },
                                               dismissError: launcher.dismissShotError))
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.35), value: check)
        .onAppear { launcher.coverVisibilityChanged(true) }
        .onDisappear { launcher.coverVisibilityChanged(false) }
    }
}

/// The run bar's screenshot button and what it needs: offered while the app is up, disabled while a capture is under
/// way, with the reason a capture gave nothing shown under the buttons for a few seconds.
struct GuestCapsuleScreenshot {
    static let label = "Screenshot for agent"
    static let errorLingers: Duration = .seconds(5)
    var isOffered: Bool
    var isCapturing: Bool
    var error: String?
    var lingers: Duration = errorLingers
    var take: () -> Void
    var dismissError: () -> Void
}

struct GuestCapsule: View {
    let onBack: () -> Void
    let onStop: () -> Void
    let onRebuild: () -> Void
    let screenshot: GuestCapsuleScreenshot

    var body: some View {
        // A capsule while it holds one row of buttons; rounded corners once the error line makes it taller.
        if screenshot.error == nil {
            content.framed(Capsule())
        } else {
            content.framed(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private var content: some View {
        VStack(spacing: 4) {
            buttons
            if let error = screenshot.error { errorLine(error) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .task(id: screenshot.error) {
            guard screenshot.error != nil else { return }
            try? await Task.sleep(for: screenshot.lingers)
            screenshot.dismissError()
        }
    }

    private var buttons: some View {
        HStack(spacing: 4) {
            Button("Back to editor", systemImage: "chevron.left", action: onBack)
            Divider().frame(height: 18)
            Button("Stop", systemImage: "stop.fill", role: .destructive, action: onStop)
            Button("Rebuild", systemImage: "arrow.clockwise", action: onRebuild)
            if screenshot.isOffered {
                Button(GuestCapsuleScreenshot.label, systemImage: "camera", action: screenshot.take)
                    .disabled(screenshot.isCapturing)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }

    private func errorLine(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)   // the bar sits over the app: don't let a line take the screen
            .frame(maxWidth: 280)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.updatesFrequently)
    }
}

private extension View {
    func framed<S: InsettableShape>(_ shape: S) -> some View {
        background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(.separator))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
            .padding(.top, 8)
            .accessibilityElement(children: .contain)
    }
}

/// Re-parents the runtime's guest controller each time the cover is shown.
struct GuestContainer: UIViewControllerRepresentable {
    let guest: UIViewController

    func makeUIViewController(context: Context) -> GuestContainerController {
        GuestContainerController()
    }

    func updateUIViewController(_ container: GuestContainerController, context: Context) {
        container.show(guest)
    }

    static func dismantleUIViewController(_ container: GuestContainerController, coordinator: ()) {
        container.show(nil)
    }
}

final class GuestContainerController: UIViewController {
    private weak var current: UIViewController?

    func show(_ guest: UIViewController?) {
        guard current !== guest else { return }
        if let current {
            current.willMove(toParent: nil)
            current.view.removeFromSuperview()
            current.removeFromParent()
        }
        current = guest
        guard let guest else { return }
        guest.willMove(toParent: nil)
        guest.view.removeFromSuperview()
        guest.removeFromParent()
        addChild(guest)
        guest.view.frame = view.bounds
        guest.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(guest.view)
        guest.didMove(toParent: self)
    }
}
