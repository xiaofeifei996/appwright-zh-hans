import EditRunKit
import Foundation
import Observation
import os
import UIKit
import UniformTypeIdentifiers

/// App-wide runtime wiring: LiveContainer host setup, the Keychain certificate (injected into LiveContainer as
/// a provider, so it never touches defaults or an app group), the SideStore/AltStore import callback and p12 file import.
@MainActor @Observable
final class RuntimeServices {
    static let urlScheme = CertificateCallback.defaultScheme
    private static let teamIdKey = "runtime.certificateTeamId"

    let runtime: any GuestRuntime
    let launcher: GuestLauncher
    /// The one scheduler every guest's notifications go through (P-12): the launcher's channel, project deletion and
    /// the Notifications sheet share its caps.
    var notifications: GuestNotificationScheduler? { launcher.notifications }
    private let store: CertificateKeychain
    private let defaults: UserDefaults

    /// Only a callback answering our own "Import from SideStore/AltStore" tap, and validating, may replace the certificate.
    /// Validation (OpenSSL) runs off the main actor.
    private let importer: CertificateImportCoordinator
    private static let log = Logger(subsystem: "studio.blackpaw.appwright", category: "certificate")

    private(set) var hasCertificate = false
    private(set) var teamId: String?
    /// The store that installed Appwright, detected once at launch; nil when neither could be found.
    let installingStore: SigningStore?
    /// The import options in display order: the installing store first, the file import last.
    var importOptions: [CertificateImportOption] { StoreDetector.importOptions(detected: installingStore) }
    /// Whose certificate export the pending callback import is waiting on, for the expiry message.
    private var armedStore: SigningStore?
    /// True while a claimed certificate is being validated, for a spinner.
    var isImporting: Bool { importer.isImporting }
    /// The outcome of the last import, for the UI. Never contains certificate material.
    var importMessage: String?

    init(runtime: any GuestRuntime, store: CertificateKeychain = CertificateKeychain(items: SecItemKeychainItems()),
         defaults: UserDefaults = .standard, installRoot: URL = .documentsDirectory,
         agentChecks: AgentCheckTracker? = nil, notificationCenter: (any GuestNotificationCenter)? = nil) {
        self.runtime = runtime
        let notifications = GuestNotificationScheduler(center: notificationCenter ?? LiveGuestNotificationCenter())
        self.launcher = GuestLauncher(runtime: runtime, certificate: { try? store.load() }, installRoot: installRoot,
                                      agentChecks: agentChecks, notifications: notifications)
        self.store = store
        self.defaults = defaults
        self.installingStore = Self.detectInstallingStore()
        // The runtime's own reader (LiveContainer/ZSign) decides, so import and signing can't disagree.
        let validator = SigningCertificateValidator { [runtime] certificate in runtime.readSigner(certificate) }
        self.importer = CertificateImportCoordinator(gate: CertificateImportGate(store: store),
                                                     validate: { validator.validate($0) })
        ODSLCRuntime.prepareHost(withURLScheme: Self.urlScheme)
        LCUtils.setCertificateProvider {
            guard let cert = try? store.load() else { return nil }
            return LCCertificate(p12Data: cert.p12, password: cert.password)
        }
        refresh()
    }

    static func live(installRoot: URL = .documentsDirectory, agentChecks: AgentCheckTracker? = nil,
                     notificationCenter: (any GuestNotificationCenter)? = nil) -> RuntimeServices {
        RuntimeServices(runtime: GuestRuntimeFactory.live(), installRoot: installRoot, agentChecks: agentChecks,
                        notificationCenter: notificationCenter)
    }

    func certificate() -> ImportedCertificate? { try? store.load() }

    func refresh() {
        hasCertificate = (try? store.load()) != nil
        teamId = hasCertificate ? defaults.string(forKey: Self.teamIdKey) : nil
    }

    /// Mirrors LiveContainer: a store declares a UTType named for the app it installed; otherwise ask whether a
    /// store's URL scheme opens. Runs on the main actor, once.
    private static func detectInstallingStore() -> SigningStore? {
        StoreDetector(bundleId: Bundle.main.bundleIdentifier ?? "",
                      isTypeDeclared: { UTType($0) != nil },
                      canOpen: { scheme in
                          URL(string: "\(scheme)://").map { UIApplication.shared.canOpenURL($0) } ?? false
                      }).detect()
    }

    /// Arms a single-use import (see `CertificateImportGate`) and opens the store's certificate export.
    func beginImport(_ store: SigningStore) {
        importer.arm()
        armedStore = store
        importMessage = nil
        UIApplication.shared.open(CertificateCallback.importURL(for: store)) { [weak self] opened in
            guard !opened else { return }
            Task { @MainActor in
                self?.importer.disarm()
                self?.importMessage = StoreCopy.openFailed(store)
            }
        }
    }

    /// The pipeline notice's button: starts the installing store's import. False when no store is known,
    /// so the caller opens Signing & Runtime and the user picks a way to import.
    @discardableResult
    func beginImportFromNotice() -> Bool {
        guard let installingStore else { return false }
        beginImport(installingStore)
        return true
    }

    /// Imports a p12 the user picked. Returns the failure to show next to the password field, nil on success.
    /// Logs only the stage; the file and password never leave this call.
    func importFile(_ data: Data, password: String) async -> String? {
        importMessage = nil
        return apply(await importer.importFile(data, password: password))
    }

    /// `appwright://certificate?...` from SideStore or AltStore. Other URLs are ignored (returns false). The import
    /// itself finishes asynchronously: the callback is claimed at once, validation runs off the main actor.
    @discardableResult
    func handleOpenURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == Self.urlScheme else { return false }
        Task { await process(url) }
        return true
    }

    private func process(_ url: URL) async {
        let outcome = await importer.handle(url)
        if case .ignored(.expired) = outcome {
            let retry = StoreCopy.retryHint(.store(armedStore ?? .sideStore))
            importMessage = "The import took too long. \(retry)"
        }
        if let failure = apply(outcome) { importMessage = failure }
    }

    /// Logs the outcome (never material) and updates state. Returns the message for a rejected import.
    private func apply(_ outcome: CertificateImportOutcome) -> String? {
        let event: String
        var failure: String?
        switch outcome {
        case .ignored(.notPending):
            // Any app can open our scheme; never log the URL, it may carry a certificate and password.
            event = "certificate callback ignored: no import pending"
        case .ignored(.expired):
            event = "certificate callback ignored: pending import expired"
        case .rejected(let rejection):
            event = "certificate import rejected at stage \(rejection.stage)"
            failure = rejection.localizedDescription
        case .imported(let team):
            event = "certificate imported (team \(team))"
            defaults.set(team, forKey: Self.teamIdKey)
            importMessage = "Certificate imported (team \(team))."
        }
        Self.log.notice("\(event, privacy: .public)")
        refresh()
        return failure
    }
}
