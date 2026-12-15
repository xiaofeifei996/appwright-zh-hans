import Foundation

/// What asking the running app for a screenshot came to.
public enum OnDemandShotResult: Equatable, Sendable {
    /// The app's screen as the PNG it wrote.
    case image(Data)
    /// The app never answered inside the window.
    case timeout
    /// The app answered with a solid, empty frame.
    case blank
    /// The app is gone, or its answer couldn't be read or isn't an image.
    case missing
}

/// Asks the running guest for a screenshot of itself, over the capture folder it shares with the host. Each ask is
/// named by a fresh random token: the host creates `req-<token>`, nudges the guest (`trigger`: a Darwin notification on
/// a device; the guest also watches the folder), and waits for `req-<token>.png`, which the guest renames into place
/// when it is complete. A guest can't plant an answer ahead of a tap, because the name isn't known until the tap, and
/// a reply that already exists when the request is made is refused. The answer is read without following links and
/// checked like the agent's screenshot before it is trusted; cleanup unlinks regular files only.
@MainActor
public final class OnDemandShot {
    /// How long to wait for the answer, and how often to look.
    public static let timeoutMs = 1500
    public static let pollMs = 50
    /// A retina screen's PNG is a few MB; refuse a file far beyond that rather than decode it.
    static let maxBytes = 25 * 1024 * 1024

    private let captureDirectory: URL
    private let processor: any ScreenshotProcessing
    private let makeToken: @Sendable () -> String
    private let trigger: @MainActor (String) -> Void
    private let isAlive: @MainActor () -> Bool
    private let tick: @MainActor () async -> Void

    /// `tick` is one poll interval's sleep, injected so tests count polls instead of waiting. `makeToken` names each
    /// request; it must be unpredictable (a UUID).
    public init(captureDirectory: URL, processor: any ScreenshotProcessing = ImageIOScreenshotProcessor(),
                makeToken: @escaping @Sendable () -> String = { UUID().uuidString },
                trigger: @escaping @MainActor (String) -> Void, isAlive: @escaping @MainActor () -> Bool,
                tick: @escaping @MainActor () async -> Void) {
        self.captureDirectory = captureDirectory
        self.processor = processor
        self.makeToken = makeToken
        self.trigger = trigger
        self.isAlive = isAlive
        self.tick = tick
    }

    public func capture() async -> OnDemandShotResult {
        guard isAlive(), let location = GuestCaptureLocation.split(captureDirectory: captureDirectory) else { return .missing }
        let token = makeToken()
        let request = "req-\(token)", answer = "req-\(token).png"
        let answerURL = captureDirectory.appendingPathComponent(answer)
        // Nothing may answer before the question: a reply that is already there was planted, whatever it holds.
        guard !Self.exists(answerURL) else { await clean(location, [request, answer]); return .missing }
        guard ConfinedFile.createEmpty(under: location.container, path: location.path + [request]) else { return .missing }
        trigger(token)
        let arrived = await ShotAwaiter.wait(graceMs: Self.timeoutMs, pollMs: Self.pollMs, isAlive: isAlive,
                                             hasShot: { Self.exists(answerURL) }, tick: tick)
        let processor = processor
        let result: OnDemandShotResult
        if arrived {
            result = await Task.detached(priority: .userInitiated) { () -> OnDemandShotResult in
                guard let png = ConfinedFile.read(under: location.container, path: location.path + [answer], maxBytes: Self.maxBytes),
                      let processed = try? processor.process(png: png) else { return .missing }
                return processed.blank ? .blank : .image(png)
            }.value
        } else {
            result = isAlive() ? .timeout : .missing
        }
        await clean(location, [request, answer])
        return result
    }

    /// A link counts as there (the read refuses it); only a missing name doesn't.
    private nonisolated static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// Best effort, off the main actor: unlinks the files we expect if they are regular files, and nothing else.
    private func clean(_ location: (container: URL, path: [String]), _ names: [String]) async {
        await Task.detached(priority: .utility) {
            for name in names { _ = ConfinedFile.removeRegular(under: location.container, path: location.path + [name]) }
        }.value
    }
}
