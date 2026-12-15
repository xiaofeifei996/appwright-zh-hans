import EditRunKit
import Security
import UIKit

/// The embedded LiveContainer runtime (vendor/LiveContainer): ZSign signing in-process and the guest in our
/// LiveProcess extension, hosted with LiveContainer's AppSceneViewController (via ODSGuestHostViewController).
/// Device only. Never logs the certificate.
@MainActor
final class LCRuntimeBridge: GuestRuntime {
    private var host: ODSGuestHostViewController?

    var extensionBundleId: String? { LCUtils.liveProcessBundleIdentifier() }
    var isRunning: Bool { host?.isRunning ?? false }
    var requiresCertificate: Bool { true }
    var kind: GuestLaunchRecord.Runtime { .embedded }

    /// `getCertTeamId` answers nil for every failure, so the cause is recovered here: ZSign's `ZSigner` class exists
    /// only once LiveContainer's dlopen of ZSign.dylib succeeded; Security is asked about the password only after
    /// the signer failed (it can't open SideStore's MAC-less exports, so it never decides success).
    nonisolated func readSigner(_ certificate: ImportedCertificate) -> SignerRead {
        if let teamId = LCUtils.getCertTeamId(withKeyData: certificate.p12, password: certificate.password) {
            return .teamId(teamId)
        }
        guard NSClassFromString("ZSigner") != nil else { return .signerUnavailable }
        var items: CFArray?
        let status = SecPKCS12Import(certificate.p12 as CFData,
                                     [kSecImportExportPassphrase as String: certificate.password] as CFDictionary, &items)
        return status == errSecAuthFailed ? .wrongPassword : .unreadable
    }

    func sign(_ guest: InstalledGuest, force: Bool) async -> GuestSignOutcome {
        let clock = ContinuousClock()
        let start = clock.now
        guard let info = LCAppInfo(bundlePath: guest.appURL.path) else {
            return GuestSignOutcome(error: "LCAppInfo could not open \(guest.folderName)", signMilliseconds: 0,
                                    signatureValid: false, verifyMilliseconds: 0)
        }
        let error: String? = await withCheckedContinuation { continuation in
            info.patchExecAndSignIfNeed(completionHandler: { success, message in
                continuation.resume(returning: success ? nil : (message ?? "signing failed"))
            }, progressHandler: { _ in }, forceSign: force)
        }
        let signed = clock.now
        let valid = ODSLCRuntime.checkCodeSignature(atPath: Self.executablePath(of: guest))
        return GuestSignOutcome(error: error, signMilliseconds: Self.ms(start.duration(to: signed)),
                                signatureValid: valid, verifyMilliseconds: Self.ms(signed.duration(to: clock.now)))
    }

    func launch(_ spec: GuestLaunchSpec, onEvent: @escaping @MainActor (GuestEvent) -> Void) -> UIViewController {
        host?.killNow()
        let controller = ODSGuestHostViewController(
            folderName: spec.guest.folderName, dataUUID: spec.guest.dataUUID, runId: spec.runId,
            shotAtMs: spec.shotAtMs.map { NSNumber(value: $0) },
            agentCheck: spec.agentCheck != nil,
            agentAccessibility: spec.agentAccessibility,
            onStart: { pid in onEvent(.started(pid: pid)) },
            onFirstScene: { onEvent(.firstScene) },
            onError: { message in onEvent(.failed(message)) },
            onExit: { onEvent(.exited) })
        host = controller
        return controller
    }

    func stop() { host?.terminate() }
    func kill() { host?.killNow() }
    func terminate(_ controller: UIViewController) { (controller as? ODSGuestHostViewController)?.terminate() }

    private static func executablePath(of guest: InstalledGuest) -> String {
        let info = NSDictionary(contentsOf: guest.appURL.appendingPathComponent("Info.plist"))
        let name = info?["CFBundleExecutable"] as? String ?? guest.appURL.deletingPathExtension().lastPathComponent
        return guest.appURL.appendingPathComponent(name).path
    }

    private static func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
}
