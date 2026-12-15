import Foundation
import Observation

/// Runs a certificate import end to end without blocking the main actor: the gate claims the callback
/// synchronously (so a second callback is already `.notPending`), validation runs on a background task,
/// then the gate completes the import back on the main actor.
@MainActor @Observable
public final class CertificateImportCoordinator {
    public typealias Validate = @Sendable (ImportedCertificate) async -> Result<String, CertificateImportRejection>

    /// True from the claim until the outcome is known, for a spinner.
    public private(set) var isImporting = false

    @ObservationIgnored private var gate: CertificateImportGate
    @ObservationIgnored private let validate: Validate

    public init(gate: CertificateImportGate, validate: @escaping Validate) {
        self.gate = gate
        self.validate = validate
    }

    public var isPending: Bool { gate.isPending }

    /// Called right before opening a store's certificate export.
    public func arm() { gate.arm() }

    /// Cancels the pending import, e.g. when the store couldn't be opened.
    public func disarm() { gate.disarm() }

    /// Larger than any real certificate export (a p12 with a chain is a few KB).
    public static let maxFileSize = 256 * 1024

    /// Imports a p12 the user picked, through the same validation and store as a callback. A file import is the
    /// user's own action, so it cancels any pending callback import. Nothing here logs or returns the password.
    public func importFile(_ data: Data, password: String) async -> CertificateImportOutcome {
        gate.disarm()
        guard data.count <= Self.maxFileSize else { return .rejected(.fileTooLarge) }
        guard PFXShape.looksLikePFX(data) else { return .rejected(.notP12) }
        let certificate = ImportedCertificate(p12: data, password: password)
        isImporting = true
        defer { isImporting = false }
        let validate = validate
        let validation = await Task.detached { await validate(certificate) }.value
        return gate.complete(certificate, validation)
    }

    public func handle(_ url: URL) async -> CertificateImportOutcome {
        let certificate: ImportedCertificate
        switch gate.claim(url) {
        case .ignored(let reason): return .ignored(reason)
        case .rejected(let rejection): return .rejected(rejection)
        case .validate(let claimed): certificate = claimed
        }
        isImporting = true
        defer { isImporting = false }
        // Detached, so the validator runs off the main thread whatever executor the closure would inherit.
        let validate = validate
        let validation = await Task.detached { await validate(certificate) }.value
        return gate.complete(certificate, validation)
    }
}
