import EditRunKit
import UIKit

/// What signing produced for one installed guest.
struct GuestSignOutcome: Sendable {
    /// nil on success; LiveContainer's message verbatim otherwise.
    var error: String?
    var signMilliseconds: Double
    /// `checkCodeSignature` on the guest executable after signing, and how long that check took.
    var signatureValid: Bool
    var verifyMilliseconds: Double
}

/// What a launch needs besides the installed guest: a per-launch id and where the guest's capture files go.
struct GuestLaunchSpec: Equatable, Sendable {
    let guest: InstalledGuest
    /// Names the launch's capture folder. The guest writes there itself; the host only passes the id.
    let runId: String
    /// `<guest container>/Library/Logs/Appwright/<runId>`: where the host reads `output.log` and `crash.txt`.
    let captureDirectory: URL
    /// When, in ms after the guest's bootstrap reads the launch request, it captures its screen into `shot.png` and
    /// `tree.txt` in the capture folder. Nil: the guest captures nothing.
    let shotAtMs: Int?
    /// Set only for the agent's checks, never for the user's own runs: see `GuestAgentCheck`.
    let agentCheck: GuestAgentCheck?

    /// The guest turns on application accessibility so SwiftUI builds its elements (`osw_act_enable_accessibility`).
    var agentAccessibility: Bool { agentCheck?.readsElements == true }
}

/// What an agent check asks of the guest beyond a plain launch. Every check watches Logger entries, main-thread hangs
/// and the memory peak (`osw_diag_start`); one that drives steps or takes a screenshot also turns on application
/// accessibility. The user's own runs carry none of it.
struct GuestAgentCheck: Equatable, Sendable {
    let readsElements: Bool
}

enum GuestEvent: Equatable, Sendable {
    case started(pid: Int32)
    case firstScene
    /// The launch failed before or while the guest started (LiveProcess's message verbatim).
    case failed(String)
    /// The guest process is gone (killed, stopped, crashed or exited; the extension gives no status).
    case exited
}

/// Runs compiled guests. `LCRuntimeBridge` uses the embedded LiveContainer runtime on device;
/// `StubGuestRuntime` stands in on the simulator, where scene hosting isn't available.
@MainActor
protocol GuestRuntime: AnyObject {
    /// The LiveProcess extension's bundle ID, or nil if it isn't embedded/registered.
    var extensionBundleId: String? { get }
    var isRunning: Bool { get }
    /// Whether launching needs an imported signing certificate (the simulator stub signs nothing).
    var requiresCertificate: Bool { get }
    /// What the launch record says ran the guest.
    var kind: GuestLaunchRecord.Runtime { get }
    /// Safe off the main actor: it reads the p12 with OpenSSL and touches no shared state.
    nonisolated func readSigner(_ certificate: ImportedCertificate) -> SignerRead
    /// LiveContainer's patch + ZSign signing (`patchExecAndSignIfNeed`), then `checkCodeSignature`.
    func sign(_ guest: InstalledGuest, force: Bool) async -> GuestSignOutcome
    /// Starts the guest in LiveProcess; the returned controller shows its scene. Replaces any previous guest.
    func launch(_ spec: GuestLaunchSpec, onEvent: @escaping @MainActor (GuestEvent) -> Void) -> UIViewController
    /// SIGTERM, then SIGKILL after 3 s.
    func stop()
    /// Immediate SIGKILL.
    func kill()
    /// Terminates the guest behind `controller` (an earlier `launch` result), whether or not it is the current one.
    /// For a guest that started after it was replaced: nothing else holds that process.
    func terminate(_ controller: UIViewController)
}

enum GuestRuntimeFactory {
    @MainActor static func live() -> any GuestRuntime {
        #if targetEnvironment(simulator)
        StubGuestRuntime()
        #else
        LCRuntimeBridge()
        #endif
    }
}

/// Simulator stand-in: signs nothing, "launches" a placeholder screen and reports the same events.
///
/// Models the device's timing where it matters: a guest process only exists once its controller's view has
/// loaded (and, with `holdsStarts`, once the scenario releases it), `kill` does nothing to a guest that hasn't
/// started, and a new `launch` replaces the runtime's current guest without waiting for it. A guest that starts
/// after being replaced keeps running until something terminates it.
@MainActor
final class StubGuestRuntime: GuestRuntime {
    private enum Phase { case pending, running, ended }

    private final class Guest {
        let number: Int
        let onEvent: @MainActor (GuestEvent) -> Void
        weak var controller: UIViewController?
        var phase = Phase.pending
        var isHeld = false
        /// A stop request arrived while `holdsExits` was set and was swallowed: a guest slow to exit.
        var isExitHeld = false
        let captureDirectory: URL
        let shotAtMs: Int?
        /// Answers the run bar's on-demand screenshot requests while the guest runs.
        var shotResponder: StubShotResponder?
        /// What the guest draws (`content`), for the act handler's context.
        weak var content: UIViewController?
        init(number: Int, captureDirectory: URL, shotAtMs: Int?, onEvent: @escaping @MainActor (GuestEvent) -> Void) {
            self.number = number; self.captureDirectory = captureDirectory; self.shotAtMs = shotAtMs; self.onEvent = onEvent
        }
    }

    private var guests: [Int: Guest] = [:]
    private var current: Guest?
    private var launchCount = 0
    /// Scenario hook: guests whose view loads while this is true don't start until `releaseStart(of:)`.
    var holdsStarts = false
    /// Scenario hook: a stop request doesn't end the guest while this is true (a slow SIGTERM); only a kill does.
    var holdsExits = false
    /// Launch numbers of guests whose stop request is being held.
    var heldExitNumbers: [Int] { guests.values.filter(\.isExitHeld).map(\.number).sorted() }

    /// Launch numbers (1-based, in `launch` order) of guests whose process is alive.
    var liveGuestNumbers: [Int] { guests.values.filter { $0.phase == .running }.map(\.number).sorted() }
    var launches: Int { launchCount }
    /// Scenario hook: what the guest of each launch (by its 1-based launch number) prints and how it dies. A launch
    /// without a script is silent and healthy.
    var script: [Int: StubLaunchScript] = [:]
    /// Scenario hook: whether guests answer the run bar's screenshot requests (false: they never do).
    var answersShots = true
    /// P-12: the host's replies to each launch's scripted `notifyRequests` (nil: unanswered), by launch number.
    private(set) var notifyReplies: [Int: [Data?]] = [:]
    /// Screenshot hook: what each guest draws instead of the stub's label.
    var content: (() -> UIViewController)?
    /// P-11 hook: guests run the agent's steps with the shipping act handler (GuestAct.m) over their `content`, and
    /// record Logger entries, hangs and memory (GuestDiag.m) like the device guest.
    var drivesSteps = false
    /// Each launch's `agentAccessibility` and whether it started diagnostics, in order, while `drivesSteps` (the steps
    /// e2e checks the gating with them).
    private(set) var accessibilityLaunches: [Bool] = []
    private(set) var diagnosticsLaunches: [Bool] = []

    init(requiresCertificate: Bool = false,
         extensionBundleId: String? = "stub.simulator.LiveProcess",
         signOutcome: GuestSignOutcome = GuestSignOutcome(error: nil, signMilliseconds: 0, signatureValid: true,
                                                          verifyMilliseconds: 0)) {
        self.requiresCertificate = requiresCertificate
        self.extensionBundleId = extensionBundleId
        self.signOutcome = signOutcome
    }
    var heldStartNumbers: [Int] { guests.values.filter(\.isHeld).map(\.number).sorted() }
    /// Like the device: false until the guest's process has started.
    var isRunning: Bool { current?.phase == .running }

    /// Scenario knobs, defaulting to the simulator's behaviour (extension present, no certificate needed, signing
    /// succeeds). A scenario can change them between launches to exercise the launcher's failure paths.
    var extensionBundleId: String?
    var requiresCertificate: Bool
    var signOutcome: GuestSignOutcome
    var kind: GuestLaunchRecord.Runtime { .stub }
    nonisolated func readSigner(_ certificate: ImportedCertificate) -> SignerRead { .unreadable }

    func sign(_ guest: InstalledGuest, force: Bool) async -> GuestSignOutcome { signOutcome }

    func launch(_ spec: GuestLaunchSpec, onEvent: @escaping @MainActor (GuestEvent) -> Void) -> UIViewController {
        let guest = spec.guest
        if let old = current { kill(old) } // like the device: only a guest that already started is killed
        launchCount += 1
        // Like LCBootstrap, before any of the guest's own code runs: the content below may log as soon as it's drawn.
        if drivesSteps {
            accessibilityLaunches.append(spec.agentAccessibility)
            diagnosticsLaunches.append(spec.agentCheck != nil)
            // As the guest's bootstrap does (P-11). In-process here, so once on it stays on for the host too.
            if spec.agentAccessibility { osw_act_enable_accessibility() }
            if spec.agentCheck != nil { osw_diag_start(spec.captureDirectory.path) } else { osw_diag_stop() }   // not the last check's
        }
        let next = Guest(number: launchCount, captureDirectory: spec.captureDirectory, shotAtMs: spec.shotAtMs, onEvent: onEvent)
        guests[next.number] = next
        current = next
        let drawn = content?()
        let controller = StubGuestViewController(text: "Stub guest runtime (simulator)\n\(guest.folderName)",
                                                 content: drawn)
        next.controller = controller
        next.content = drawn
        // Like the real runtime, nothing starts until the controller's view loads: a launcher that never
        // presents the controller hangs here instead of passing on the simulator.
        controller.onViewDidLoad = { [weak self] in
            Task { @MainActor in
                guard let self, next.phase == .pending else { return }
                if self.holdsStarts { next.isHeld = true } else { self.start(next) }
            }
        }
        return controller
    }

    func stop() {
        guard let current else { return }
        if holdsExits, current.phase == .running { current.isExitHeld = true; return }
        end(current)
    }
    func kill() { if let current { kill(current) } }
    func terminate(_ controller: UIViewController) {
        if let guest = guests.values.first(where: { $0.controller === controller }) { end(guest) }
    }
    /// The current guest dies on its own: an exit nobody requested, which the host reads as a crash.
    func simulateCrash() { stop() }
    /// A held guest finally starts, whatever has replaced it since.
    func releaseStart(of number: Int) {
        guard let guest = guests[number], guest.isHeld else { return }
        guest.isHeld = false
        start(guest)
    }

    private func start(_ guest: Guest) {
        guard guest.phase == .pending else { return }
        guest.phase = .running
        let scripted = script[guest.number]
        scripted?.writeCaptureFiles(to: guest.captureDirectory)
        // Like the guest, the stub captures only when the launch asked for it.
        if guest.shotAtMs != nil { StubLaunchScript.writeShotFiles(to: guest.captureDirectory) }
        guest.shotResponder = StubShotResponder(directory: guest.captureDirectory,
                                                runId: guest.captureDirectory.lastPathComponent,
                                                isAnswering: { [weak self] in self?.answersShots ?? false },
                                                act: drivesSteps ? { [weak guest] directory, token in
                                                    guard let guest else { return }
                                                    osw_act_handle(directory.path, token, Self.actContext(for: guest), nil)
                                                } : nil)
        guest.onEvent(.started(pid: Int32(guest.number)))
        guest.onEvent(.firstScene)
        if let requests = scripted?.notifyRequests, !requests.isEmpty { sendNotifyRequests(requests, from: guest) }
        if let scripted, scripted.crash != nil { scheduleCrash(of: guest, after: scripted.crashDelay) }
    }

    /// The stub guest's notification calls, one after another like a guest awaiting each completion.
    private func sendNotifyRequests(_ requests: [Data], from guest: Guest) {
        let directory = guest.captureDirectory, number = guest.number
        Task { @MainActor [weak self] in
            for request in requests {
                let reply = await StubNotifyClient.send(request, directory: directory, runId: directory.lastPathComponent)
                self?.notifyReplies[number, default: []].append(reply)
            }
        }
    }

    /// The guest dies by itself after `delay`, unless something ended it first.
    private func scheduleCrash(of guest: Guest, after delay: Duration) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            self?.end(guest)
        }
    }

    private func kill(_ guest: Guest) { end(guest) }

    /// The guest's own views only: its controller's view plus whatever its content presented (an alert, a sheet), never
    /// the host's cover around it.
    private static func actContext(for guest: Guest) -> OSWActContext {
        let context = OSWActContext()
        context.roots = { [weak guest] in
            guard let root = guest?.controller?.view else { return [] }
            return [root] + presentedChain(from: guest?.content).compactMap(\.view).filter { !root.isDescendant(of: $0) }
        }
        // The root of the guest's chain: the act handler walks what it presented from here (and only dismisses those).
        context.topController = { [weak guest] in guest?.content }
        // The guest's own view, not its window: the window also holds the host's check banner and scrim.
        context.shotView = { [weak guest] in guest?.controller?.view }
        return context
    }

    private static func presentedChain(from controller: UIViewController?) -> [UIViewController] {
        Array(sequence(first: controller?.presentedViewController) { $0?.presentedViewController }.prefix { $0 != nil }.compactMap { $0 })
    }

    private func end(_ guest: Guest) {
        guard guest.phase == .running else { return }
        guest.phase = .ended
        guest.shotResponder?.stop()
        guest.shotResponder = nil
        if drivesSteps, guest === current { osw_diag_stop() }   // a replaced guest ending late keeps the new one's capture
        guest.isExitHeld = false
        guest.onEvent(.exited)
    }
}

private final class StubGuestViewController: UIViewController {
    var onViewDidLoad: (() -> Void)?
    private let text: String
    private let content: UIViewController?

    init(text: String, content: UIViewController? = nil) {
        self.text = text
        self.content = content
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let content {
            addChild(content)
            content.view.frame = view.bounds
            content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(content.view)
            content.didMove(toParent: self)
            onViewDidLoad?()
            return
        }
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .white
        view.backgroundColor = .darkGray
        label.frame = view.bounds
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(label)
        onViewDidLoad?()
    }
}
