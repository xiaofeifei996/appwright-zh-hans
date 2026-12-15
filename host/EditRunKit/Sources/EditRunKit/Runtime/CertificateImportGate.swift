import Foundation

/// Where an accepted signing certificate goes (the host's Keychain).
public protocol CertificateStore {
    func save(_ certificate: ImportedCertificate) throws
}

/// Why a certificate callback was dropped without being looked at.
public enum CertificateImportIgnoreReason: Equatable, Sendable {
    /// No import was started from our UI: any app can open our URL scheme.
    case notPending
    /// The user started an import, but the callback came after the window closed.
    case expired
}

/// Why a solicited callback was refused, by stage. The stage is for logs; the message is plain language for people.
/// Neither includes certificate material.
public enum CertificateImportRejection: Error, Equatable, Sendable, LocalizedError {
    /// The callback URL didn't carry a usable certificate and password.
    case decode(CertificateCallbackError)
    /// LiveContainer's signer couldn't open the p12 with the password.
    case openP12
    /// The p12 was readable but its password is wrong.
    case wrongPassword
    /// The signing framework (ZSign) didn't load, so the p12 couldn't be checked at all.
    case signerUnavailable
    /// A chosen file isn't a PKCS#12 container at all.
    case notP12
    /// A chosen file is larger than any certificate export.
    case fileTooLarge
    /// The p12 opened, but its certificate has no team ID (OU).
    case teamId
    case saveFailed

    /// Short stage name for logs.
    public var stage: String {
        switch self {
        case .decode: "decode"
        case .openP12: "open p12"
        case .wrongPassword: "password"
        case .signerUnavailable: "signer unavailable"
        case .notP12: "not p12"
        case .fileTooLarge: "file size"
        case .teamId: "team ID"
        case .saveFailed: "save"
        }
    }

    public var errorDescription: String? {
        let detail = switch self {
        case .decode(let error): error.errorDescription ?? "The callback couldn't be read."
        case .openP12: "Wrong password, or the file is damaged."
        case .wrongPassword: "That password is wrong."
        case .signerUnavailable: "Signing support couldn't load, so the certificate can't be checked. Reinstall Appwright and try again."
        case .notP12: "That file isn't a .p12 certificate."
        case .fileTooLarge: "That file is too large to be a signing certificate."
        case .teamId: "The certificate has no team ID, so it can't sign apps."
        case .saveFailed: "The certificate couldn't be saved to the Keychain."
        }
        return "\(detail) Your current certificate is unchanged."
    }
}

public enum CertificateImportOutcome: Equatable, Sendable {
    case ignored(CertificateImportIgnoreReason)
    case rejected(CertificateImportRejection)
    case imported(teamId: String)
}

/// What `CertificateImportGate.claim` decided about a callback.
public enum CertificateImportClaim: Equatable, Sendable {
    case ignored(CertificateImportIgnoreReason)
    case rejected(CertificateImportRejection)
    /// A decoded certificate answering our pending import; it still has to validate.
    case validate(ImportedCertificate)
}

/// Accepts a certificate callback from SideStore or AltStore only in answer to an import the user started, and only stores it
/// once it validates, so a callback opened by another app can't replace the working signing identity.
///
/// - The pending import is armed by "Import from SideStore/AltStore", expires after `window` and is used up by the
///   next callback, whatever the outcome.
/// - Validation is the caller's step between `claim` and `complete`, so it can run off the main actor:
///   it returns the certificate's team ID, or the stage that rejected it.
public struct CertificateImportGate {
    public static let defaultWindow: TimeInterval = 5 * 60

    private let store: any CertificateStore
    private let now: () -> Date
    private let window: TimeInterval
    private let callbackScheme: String
    private var expiry: Date?

    public init(store: any CertificateStore, now: @escaping () -> Date = Date.init,
                window: TimeInterval = defaultWindow, callbackScheme: String = CertificateCallback.defaultScheme) {
        self.store = store
        self.now = now
        self.window = window
        self.callbackScheme = callbackScheme
    }

    public var isPending: Bool { expiry.map { now() <= $0 } ?? false }

    /// Called right before opening a store's certificate export.
    public mutating func arm() {
        expiry = now().addingTimeInterval(window)
    }

    /// Cancels a pending callback import, e.g. when the user imports a file instead.
    public mutating func disarm() {
        expiry = nil
    }

    /// Step 1, synchronous: consumes the pending import and decodes the callback. The caller validates the
    /// returned certificate (off the main actor: it's slow) and then calls `complete`.
    public mutating func claim(_ url: URL) -> CertificateImportClaim {
        guard let expiry else { return .ignored(.notPending) }
        self.expiry = nil
        guard now() <= expiry else { return .ignored(.expired) }

        switch CertificateCallback.parse(url, callbackScheme: callbackScheme) {
        case .success(let certificate): return .validate(certificate)
        case .failure(let error): return .rejected(.decode(error))
        }
    }

    /// Step 2: saves a claimed certificate once its validation succeeded.
    public func complete(_ certificate: ImportedCertificate,
                         _ validation: Result<String, CertificateImportRejection>) -> CertificateImportOutcome {
        let teamId: String
        switch validation {
        case .success(let validated): teamId = validated
        case .failure(let rejection): return .rejected(rejection)
        }
        do {
            try store.save(certificate)
        } catch {
            return .rejected(.saveFailed)
        }
        return .imported(teamId: teamId)
    }
}
