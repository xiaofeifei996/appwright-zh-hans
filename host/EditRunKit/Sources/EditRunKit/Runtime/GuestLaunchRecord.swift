import Foundation

/// One Build & Run launch, as written to `result.json` (`launch`) and the run's `log.txt`: install, sign and
/// launch timings plus how the guest ended.
///
/// Invariant: the encoded record never contains the signing certificate or its password. `detail` is
/// free-form (errors are kept verbatim), so it can only be set through a `CertificateRedactor`.
public struct GuestLaunchRecord: Codable, Equatable, Sendable {
    public enum Runtime: String, Codable, Sendable { case embedded, stub }

    public enum Outcome: String, Codable, Sendable {
        case launched, stopped, crashed, replaced, launchFailed
        case signFailed, signatureRejected, certificateMissing, extensionMissing

        public init(_ reason: GuestSession.ExitReason) {
            switch reason {
            case .stopped: self = .stopped
            case .crashed: self = .crashed
            case .replaced: self = .replaced
            case .launchFailed: self = .launchFailed
            }
        }

        /// The outcome for an error string `LCAppInfo` reports from signing. It uses two fixed keys for certificate
        /// problems (none stored, or the signature was rejected after signing, e.g. a rotated or revoked
        /// certificate); both need a certificate import. Anything else is the signer's own message.
        public init(signError: String) {
            switch signError {
            case "lc.signer.latestCertificateInvalidErr": self = .signatureRejected
            case "lc.signer.noCertificateFoundErr": self = .certificateMissing
            default: self = .signFailed
            }
        }

        /// The verdict after signing, shared by Build & Run and launch-from-home: a sign error wins, then a failed
        /// `checkCodeSignature`. nil when the guest is signed and the signature checks out.
        public init?(signError: String?, signatureValid: Bool) {
            if let signError {
                self.init(signError: signError)
            } else if !signatureValid {
                self = .signatureRejected
            } else {
                return nil
            }
        }

        /// nil when preflight passed.
        public init?(_ preflight: LaunchPreflight.Result) {
            switch preflight {
            case .ok: return nil
            case .certificateMissing: self = .certificateMissing
            case .extensionMissing: self = .extensionMissing
            }
        }
    }

    /// What started the launch: Build & Run, or a tap on the Apps home screen (no build section in that run).
    public enum Source: String, Codable, Sendable { case build, home }

    public var runtime: Runtime
    public var build: Int
    public var source: Source
    public var outcome: Outcome
    public var installMs: Double?
    public var signMs: Double?
    public var verifyMs: Double?
    /// `checkCodeSignature` on the guest executable after signing.
    public var signatureValid: Bool?
    public var launchToFirstSceneMs: Double?
    public var editToRunMs: Double?
    /// Home launches only: from the tap to the guest's first scene.
    public var tapToFirstSceneMs: Double?
    /// How long the guest ran before it ended.
    public var ranForMs: Double?
    public private(set) var detail: String?
    /// Why the guest died, when it crashed or failed to launch and the capture files had something to say.
    public var crash: GuestCrashSummary?

    public init(runtime: Runtime, build: Int, outcome: Outcome, detail: String? = nil, source: Source = .build,
                redactor: CertificateRedactor) {
        self.runtime = runtime
        self.build = build
        self.source = source
        self.outcome = outcome
        self.detail = detail.map(redactor.redact)
    }

    /// `source` is absent in records written before the home screen existed; those were all Build & Run launches.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        runtime = try c.decode(Runtime.self, forKey: .runtime)
        build = try c.decode(Int.self, forKey: .build)
        source = try c.decodeIfPresent(Source.self, forKey: .source) ?? .build
        outcome = try c.decode(Outcome.self, forKey: .outcome)
        installMs = try c.decodeIfPresent(Double.self, forKey: .installMs)
        signMs = try c.decodeIfPresent(Double.self, forKey: .signMs)
        verifyMs = try c.decodeIfPresent(Double.self, forKey: .verifyMs)
        signatureValid = try c.decodeIfPresent(Bool.self, forKey: .signatureValid)
        launchToFirstSceneMs = try c.decodeIfPresent(Double.self, forKey: .launchToFirstSceneMs)
        editToRunMs = try c.decodeIfPresent(Double.self, forKey: .editToRunMs)
        tapToFirstSceneMs = try c.decodeIfPresent(Double.self, forKey: .tapToFirstSceneMs)
        ranForMs = try c.decodeIfPresent(Double.self, forKey: .ranForMs)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        crash = try c.decodeIfPresent(GuestCrashSummary.self, forKey: .crash)
    }

    public mutating func setDetail(_ text: String?, redactor: CertificateRedactor) {
        detail = text.map(redactor.redact)
    }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> GuestLaunchRecord {
        try JSONDecoder().decode(GuestLaunchRecord.self, from: data)
    }
}

extension GuestSession.ExitReason {
    /// The message that goes with the outcome, if any.
    public var detail: String? {
        switch self {
        case .crashed(let lastError): lastError
        case .launchFailed(let message): message
        case .stopped, .replaced: nil
        }
    }
}
