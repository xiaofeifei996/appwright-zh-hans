import Foundation
import Observation

/// Apple's download session, in memory only, for the life of the setup model. Never stored,
/// logged or shown; `AppleDownloadCookie` redacts itself in descriptions.
public final class InMemoryAppleSession: AppleSessionProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var cookie: AppleDownloadCookie?

    public init() {}

    public func set(_ cookie: AppleDownloadCookie?) { lock.lock(); self.cookie = cookie; lock.unlock() }
    public var hasCookie: Bool { lock.lock(); defer { lock.unlock() }; return cookie != nil }

    public func downloadCookie() async throws -> AppleDownloadCookie {
        lock.lock(); defer { lock.unlock() }
        guard let cookie else { throw SDKDownloadError.sessionExpired }
        return cookie
    }
}

/// One iOS SDK version: download (pause, resume, cancel), import from a Mac, delete. The phase drives
/// that version's row and screens. Apple's session and the sign-in and file-picker prompts are shared
/// across versions, so they live in `SDKLibrary`, which hands each model the session and the `Requests`
/// that raise those prompts.
@MainActor @Observable
public final class SDKSetupModel {
    public enum Phase: Equatable, Sendable {
        case missing
        /// An SDK for an older Appwright is installed.
        case outdated(version: String)
        case downloading(completed: Int, total: Int, isPaused: Bool)
        case importing(completed: Int, total: Int)
        case failed(SDKProblem)
        /// `version` is nil for an SDK bundled into a dev build.
        case installed(version: String?, bytes: Int)
    }

    /// Download and storage sizes from the pinned index, for the setup screen, and the Xcode download it names.
    public struct Sizes: Equatable, Sendable {
        public let download: Int
        public let installed: Int
        public let xipURL: URL

        public init(download: Int, installed: Int, xipURL: URL) {
            self.download = download; self.installed = installed; self.xipURL = xipURL
        }

        public var freeNeeded: Int { download * 3 / 2 }
        /// Apple's download page for the .xip: it asks for sign-in, then sets the download session.
        public var signInURL: URL {
            var parts = URLComponents(string: "https://developer.apple.com/services-account/download")!
            parts.queryItems = [URLQueryItem(name: "path", value: xipURL.path)]
            return parts.url!
        }
    }

    /// What a model asks its owner to show: the sign-in sheet, the zip picker.
    public struct Requests {
        public let signIn: @MainActor () -> Void
        public let chooseFile: @MainActor () -> Void

        public init(signIn: @escaping @MainActor () -> Void, chooseFile: @escaping @MainActor () -> Void) {
            self.signIn = signIn; self.chooseFile = chooseFile
        }

        public static let none = Requests(signIn: {}, chooseFile: {})
    }

    public let pin: SDKCatalog.Pin
    public private(set) var phase: Phase {
        didSet { keepAwakeWhileBusy() }
    }
    public private(set) var sizes: Sizes?
    /// A build holds the toolchain, so the SDK can't be deleted until it finishes.
    public private(set) var isBuildRunning = false

    private let locator: SDKLocator
    private let requests: Requests
    /// Whether this version is on disk (it stays usable while a re-download runs).
    private var isOnDisk = false
    private let session: InMemoryAppleSession
    private let makeInstaller: (any AppleSessionProvider) -> SDKInstaller
    private let loadSizes: () async -> Sizes?
    private var installer: SDKInstaller?
    private var work: Task<Void, Never>?
    private var listener: Task<Void, Never>?
    /// Short tasks the actions start (pause, cancel, delete, sizes), kept so `settle()` can wait for them.
    private var chores: [UUID: Task<Void, Never>] = [:]
    private var isPausing = false
    /// Resume was tapped while the pause was still unwinding.
    private var isResumeQueued = false
    /// Keeps the screen on while a download or import runs (the agent does the same while it works).
    private let setIdleTimerDisabled: (Bool) -> Void
    private var isKeptAwake = false

    public init(pin: SDKCatalog.Pin, locator: SDKLocator, session: InMemoryAppleSession, requests: Requests = .none,
                makeInstaller: @escaping (any AppleSessionProvider) -> SDKInstaller,
                loadSizes: @escaping () async -> Sizes?, setIdleTimerDisabled: @escaping (Bool) -> Void = { _ in }, phase: Phase? = nil) {
        self.pin = pin
        self.setIdleTimerDisabled = setIdleTimerDisabled
        self.locator = locator
        self.session = session
        self.requests = requests
        self.makeInstaller = makeInstaller
        self.loadSizes = loadSizes
        self.phase = .missing
        if let phase { self.phase = phase } else { refresh() }
        chore { [weak self] in self?.sizes = await loadSizes() }
    }

    /// This version can be built against.
    public var isInstalled: Bool {
        isOnDisk || { if case .installed = phase { true } else { false } }()
    }

    public var isBusy: Bool {
        switch phase {
        case .downloading(_, _, let isPaused): !isPaused
        case .importing: true
        default: false
        }
    }

    /// Re-reads what's installed. The phase stays put while a download or import runs.
    public func refresh() {
        let status = locator.status(sdkName: pin.sdkName, version: pin.sdkVersion)
        if case .installed = status { isOnDisk = true } else { isOnDisk = false }
        guard work == nil else { return }
        switch status {
        case let .installed(_, version, bytes): phase = .installed(version: version == SDKLocator.bundledVersion ? nil : version, bytes: bytes)
        case let .outdated(version): phase = .outdated(version: version)
        case .missing: phase = .missing
        }
    }

    public func startDownload() {
        guard work == nil else { return }
        guard session.hasCookie else { requests.signIn(); return }
        let installer = currentInstaller()
        isPausing = false
        let total = sizes?.download ?? 0
        if case let .downloading(completed, known, _) = phase {
            phase = .downloading(completed: completed, total: max(known, total), isPaused: false)
        } else {
            phase = .downloading(completed: 0, total: total, isPaused: false)
        }
        work = Task { [weak self] in
            do {
                try await installer.start()
                self?.finished(nil)
            } catch {
                self?.finished(error as? SDKDownloadError ?? .writeFailed)
            }
        }
    }

    public func pause() {
        guard case let .downloading(completed, total, false) = phase else { return }
        isPausing = true
        isResumeQueued = false
        phase = .downloading(completed: completed, total: total, isPaused: true)
        chore { [installer] in await installer?.pause() }
    }

    /// Continues a paused download. Right after a pause the paused transfer may still be
    /// unwinding; the resume then waits for it and starts as soon as it has stopped.
    public func resume() {
        guard work != nil, isPausing, case let .downloading(completed, total, true) = phase else { startDownload(); return }
        isResumeQueued = true
        phase = .downloading(completed: completed, total: total, isPaused: false)
    }

    /// Stops the download and deletes what it fetched.
    public func cancel() {
        isResumeQueued = false
        isPausing = false
        let installer = installer
        let running = work
        chore { [weak self] in
            await installer?.pause()
            _ = await running?.value
            try? await installer?.cancel()
            self?.detach()
            self?.phase = .missing
            self?.refresh()
        }
    }

    public func delete() {
        let installer = currentInstaller()
        chore { [weak self] in
            do {
                try await installer.delete()
            } catch SDKDeleteError.buildInProgress {
                self?.isBuildRunning = true  // the lock's release clears it
            } catch {}
            self?.detach()
            self?.refresh()
        }
    }

    /// Removes SDKs a delete or an update left in the trash, unless a build is reading them.
    /// Called at launch and whenever a build lets go of the toolchain.
    public func emptyTrashIfIdle() {
        let installer = installer ?? makeInstaller(session)
        chore { try? await installer.emptyTrashIfIdle() }
    }

    /// The toolchain lock was taken or released. A release also empties the trash.
    public func buildRunningChanged(_ running: Bool) {
        isBuildRunning = running
        if !running { emptyTrashIfIdle() }
    }

    /// Re-downloads over the installed SDK; the old one stays until the new one is verified.
    public func redownload() { startDownload() }

    public func importChosen(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        guard work == nil else {
            PickedCopy.discard(url)
            return
        }
        let installer = currentInstaller()
        phase = .importing(completed: 0, total: sizes?.installed ?? 0)
        work = Task { [weak self] in
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                PickedCopy.discard(url)
            }
            do {
                _ = try await installer.importSlice(from: url)
                self?.work = nil
                self?.detach()
                self?.refresh()
            } catch {
                self?.work = nil
                self?.detach()
                self?.phase = .failed(.importing(error as? SDKImportError ?? .writeFailed, version: self?.pin.sdkVersion ?? ""))
            }
        }
    }

    /// Runs the action a failure offers.
    public func perform(_ action: SDKProblem.Action) {
        switch action {
        case .signIn: requests.signIn()
        case .retry: startDownload()
        case .chooseFile: requests.chooseFile()
        case .openAgreement, .none: break
        }
    }

    /// Back to the start after a failure the person dismisses.
    public func dismissFailure() {
        guard case .failed = phase else { return }
        phase = .missing
        refresh()
    }

    /// Waits for the running download, import, cancel or delete to finish (tests).
    func settle() async {
        while work != nil || !chores.isEmpty {
            for task in chores.values { await task.value }
            await work?.value
        }
    }

    private func chore(_ body: @escaping @MainActor () async -> Void) {
        let id = UUID()
        chores[id] = Task { [weak self] in
            await body()
            self?.chores[id] = nil
        }
    }

    /// Tells the idle timer only when busy changes, so it never overrides what something else set.
    private func keepAwakeWhileBusy() {
        guard isBusy != isKeptAwake else { return }
        isKeptAwake = isBusy
        setIdleTimerDisabled(isBusy)
    }

    /// The installer for this download, created on first use with one progress listener for its whole life: a
    /// pause cancels the transfer, not the listener, so progress keeps flowing after resume.
    private func currentInstaller() -> SDKInstaller {
        if let installer { return installer }
        let installer = makeInstaller(session)
        self.installer = installer
        listener = Task { [weak self] in
            for await update in installer.progress { self?.show(update) }
        }
        return installer
    }

    private func detach() {
        listener?.cancel()
        listener = nil
        installer = nil
    }

    private func show(_ update: SDKInstaller.Progress) {
        switch phase {
        case .downloading(_, _, let isPaused):
            phase = .downloading(completed: update.completedBytes, total: update.totalBytes, isPaused: isPaused)
        case .importing:
            phase = .importing(completed: update.completedBytes, total: update.totalBytes)
        default:
            break
        }
    }

    private func finished(_ error: SDKDownloadError?) {
        work = nil
        let isResumeQueued = isResumeQueued
        self.isResumeQueued = false
        switch error {
        case nil:
            detach()
            refresh()
        case .cancelled? where isPausing:
            // Paused: keep the progress and the installer, and start again if resume was tapped meanwhile.
            if isResumeQueued { startDownload() }
        case .cancelled?:
            detach()
            refresh()
        case .sessionExpired?:
            session.set(nil)
            phase = .failed(.download(.sessionExpired))
        case let error?:
            phase = .failed(.download(error))
        }
    }
}
