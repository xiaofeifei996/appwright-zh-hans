import Foundation
import Observation

/// Why `SDKLibrary.delete` said no.
public enum SDKDeleteRefusal: Error, Equatable, Sendable {
    /// The default SDK stays while another installed version could take over: choose that one first.
    case isDefault
    /// A build holds the toolchain.
    case buildInProgress
}

/// Every iOS SDK version the catalog lists, one `SDKSetupModel` each, behind what they share: Apple's sign-in
/// session, the sign-in and file-picker prompts, the setup sheet, and the global default version.
@MainActor @Observable
public final class SDKLibrary {
    public struct Entry: Identifiable {
        public let pin: SDKCatalog.Pin
        public let model: SDKSetupModel
        public var id: String { pin.sdkVersion }
    }

    /// One per catalog version, newest first.
    public let entries: [Entry]
    /// The sign-in sheet.
    public var isSigningIn = false
    /// The zip picker.
    public var isChoosingFile = false
    /// The setup sheet offered at launch while no SDK is installed; the person can dismiss it.
    public var isPresentingSetup = false
    /// Why the last chosen zip couldn't be used, until dismissed.
    public private(set) var importProblem: SDKProblem?

    private let catalog: SDKCatalog.Catalog
    private let locator: SDKLocator
    private let buildPlatform: BuildPlatform
    private let defaults: SDKDefaults
    private let session: InMemoryAppleSession
    private let projectsUsing: (String) -> [String]
    private let sdkName: String
    private var storedDefault: String?
    /// The versions whose downloads wait for the sign-in sheet, in the order they asked.
    private var pendingDownloads: [String] = []
    /// The version the sign-in sheet is for: the first to ask.
    public var signInVersion: String? { pendingDownloads.first }
    /// What the library last told the idle timer: on while any version downloads or imports.
    private let setIdleTimerDisabled: (Bool) -> Void
    private var isKeptAwake = false
    /// The toolchain lock is held (reported by `buildRunningChanged`).
    private var isToolchainHeld = false

    public init(catalog: SDKCatalog.Catalog, locator: SDKLocator, buildPlatform: BuildPlatform, defaults: SDKDefaults,
                sdkName: String = "iphoneos", session: InMemoryAppleSession = InMemoryAppleSession(),
                makeInstaller: @escaping (SDKCatalog.Pin, any AppleSessionProvider) -> SDKInstaller,
                loadSizes: @escaping (SDKCatalog.Pin) async -> SDKSetupModel.Sizes?,
                projectsUsing: @escaping (String) -> [String] = { _ in [] },
                setIdleTimerDisabled: @escaping (Bool) -> Void = { _ in },
                /// Fixed phases by version, for screenshot scenes.
                phases: [String: SDKSetupModel.Phase] = [:]) {
        self.catalog = catalog
        self.locator = locator
        self.buildPlatform = buildPlatform
        self.defaults = defaults
        self.sdkName = sdkName
        self.session = session
        self.projectsUsing = projectsUsing
        self.setIdleTimerDisabled = setIdleTimerDisabled
        storedDefault = defaults.stored
        // The models call back into the library for prompts, so the library must exist first.
        var requestsFor: (SDKCatalog.Pin) -> SDKSetupModel.Requests = { _ in .none }
        var awakeChanged: () -> Void = {}
        entries = catalog.pins(sdkName: sdkName).map { pin in
            Entry(pin: pin, model: SDKSetupModel(
                pin: pin, locator: locator, session: session, requests: SDKSetupModel.Requests(
                    signIn: { requestsFor(pin).signIn() }, chooseFile: { requestsFor(pin).chooseFile() }),
                makeInstaller: { makeInstaller(pin, $0) }, loadSizes: { await loadSizes(pin) },
                setIdleTimerDisabled: { _ in awakeChanged() },
                phase: phases[pin.sdkVersion]))
        }
        awakeChanged = { [weak self] in self?.keepAwakeWhileBusy() }
        requestsFor = { [weak self] pin in
            SDKSetupModel.Requests(signIn: { self?.beginSignIn(for: pin.sdkVersion) }, chooseFile: { self?.isChoosingFile = true })
        }
    }

    // MARK: State

    public func entry(_ version: String) -> Entry? { entries.first { $0.pin.sdkVersion == version } }

    public func isInstalled(_ version: String) -> Bool { entry(version)?.model.isInstalled ?? false }

    /// The installed versions, newest first.
    public var installedVersions: [String] { entries.filter(\.model.isInstalled).map(\.pin.sdkVersion) }

    /// What new projects use. Empty only for an empty catalog, which the bundled one never is.
    public var defaultVersion: String {
        SDKDefaults.effectiveDefault(stored: storedDefault, installed: installedVersions, catalog: catalog, sdkName: sdkName) ?? ""
    }

    public var defaultEntry: Entry? { entry(defaultVersion) }

    /// Building needs this platform's SDK: any downloaded device SDK, or the bundled simulator one.
    public var isBuildAvailable: Bool {
        switch buildPlatform {
        case .device: !installedVersions.isEmpty
        case .simulator: { if case .installed = locator.status(for: BuildPlatform.simulator.sdkName) { true } else { false } }()
        }
    }

    /// A build holds the toolchain, so SDKs can't be deleted until it finishes.
    public var isBuildRunning: Bool { isToolchainHeld || entries.contains { $0.model.isBuildRunning } }

    public func usedBy(_ version: String) -> [String] { projectsUsing(version) }

    // MARK: Actions

    public func makeDefault(_ version: String) throws(SDKDefaultsError) {
        try defaults.setDefault(version, installed: installedVersions)
        storedDefault = version
    }

    /// Starts one version's download, asking to sign in first when Apple's session is missing.
    public func download(_ version: String) { entry(version)?.model.startDownload() }

    /// The sign-in sheet read Apple's download session: keep it in memory and start the download that asked for it.
    public func signedIn(_ cookie: AppleDownloadCookie) {
        session.set(cookie)
        isSigningIn = false
        let waiting = pendingDownloads
        pendingDownloads = []
        waiting.forEach(download)
    }

    /// The sign-in sheet was dismissed without signing in.
    public func cancelSignIn() {
        isSigningIn = false
        pendingDownloads = []
    }

    public func delete(_ version: String) throws(SDKDeleteRefusal) {
        guard let entry = entry(version), entry.model.isInstalled else { return }
        if version == defaultVersion, installedVersions.count > 1 { throw .isDefault }
        if isBuildRunning { throw .buildInProgress }
        entry.model.delete()
    }

    /// Offers the setup sheet at launch when no SDK is installed and the default one has nothing under way.
    public func offerSetupIfNeeded() {
        guard installedVersions.isEmpty, let phase = defaultEntry?.model.phase else { return }
        switch phase {
        case .missing, .outdated: isPresentingSetup = true
        default: break
        }
    }

    public func chooseFile() { isChoosingFile = true }

    /// Installs a chosen slice zip into the version its `SDKSettings.json` declares.
    public func importChosen(_ result: Result<URL, Error>) {
        guard case let .success(url) = result else { return }
        importProblem = nil
        let scoped = url.startAccessingSecurityScopedResource()
        let declared = Result { try SliceZipVersion.declared(by: url) }
        if scoped { url.stopAccessingSecurityScopedResource() }
        switch declared {
        case let .success(version):
            guard let entry = entry(version) else {
                PickedCopy.discard(url)
                importProblem = .importing(.unsupportedVersion(version), version: version)
                return
            }
            entry.model.importChosen(.success(url))
        case .failure:
            PickedCopy.discard(url)
            importProblem = .importing(.notASliceZip, version: "")
        }
    }

    public func dismissImportProblem() { importProblem = nil }

    /// Removes SDKs a delete or an update left in the trash, unless a build is reading them.
    public func emptyTrashIfIdle() { entries.first?.model.emptyTrashIfIdle() }

    /// The toolchain lock was taken or released. A release also empties the trash.
    public func buildRunningChanged(_ running: Bool) {
        isToolchainHeld = running
        for entry in entries { entry.model.buildRunningChanged(running) }
    }

    /// The screen stays on while any version works, so one finishing doesn't let it sleep during another.
    private func keepAwakeWhileBusy() {
        let isBusy = entries.contains { $0.model.isBusy }
        guard isBusy != isKeptAwake else { return }
        isKeptAwake = isBusy
        setIdleTimerDisabled(isBusy)
    }

    private func beginSignIn(for version: String) {
        if !pendingDownloads.contains(version) { pendingDownloads.append(version) }
        isSigningIn = true
    }
}
