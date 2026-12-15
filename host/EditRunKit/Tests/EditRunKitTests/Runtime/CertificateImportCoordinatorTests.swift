import Testing
import Foundation
@testable import EditRunKit

@MainActor
@Suite struct CertificateImportCoordinatorTests {
    final class MemoryStore: CertificateStore {
        var current: ImportedCertificate?
        func save(_ certificate: ImportedCertificate) throws { current = certificate }
    }

    final class MainThreadLog: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [Bool] = []
        func record(_ onMain: Bool) { lock.withLock { calls.append(onMain) } }
        var all: [Bool] { lock.withLock { calls } }
    }

    func callback(_ p12: String = "new-p12") throws -> URL {
        let cert = Data(p12.utf8).base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        return try #require(URL(string: "appwright://certificate?cert=\(cert)&password=pw"))
    }

    func coordinator(store: MemoryStore = MemoryStore(),
                     validate: @escaping @Sendable (ImportedCertificate) async -> Result<String, CertificateImportRejection>)
        -> CertificateImportCoordinator {
        CertificateImportCoordinator(gate: CertificateImportGate(store: store), validate: validate)
    }

    @Test func aSecondCallbackIsHandledWhileTheFirstIsStillValidating() async throws {
        let (started, startedSignal) = AsyncStream<Void>.makeStream()
        let (release, releaseSignal) = AsyncStream<Void>.makeStream()
        let store = MemoryStore()
        let coordinator = coordinator(store: store) { _ in
            startedSignal.yield()
            for await _ in release { break }
            return .success("TEAM123456")
        }
        coordinator.arm()

        let firstURL = try callback()
        let first = Task { await coordinator.handle(firstURL) }
        for await _ in started { break }
        #expect(coordinator.isImporting)

        // The main actor isn't blocked, and the single-use import is already spent.
        let second = await coordinator.handle(try callback("attacker-p12"))
        #expect(second == .ignored(.notPending))
        #expect(store.current == nil)

        releaseSignal.yield()
        #expect(await first.value == .imported(teamId: "TEAM123456"))
        #expect(!coordinator.isImporting)
        #expect(store.current != nil)
    }

    @Test func theValidatorNeverRunsOnTheMainThread() async throws {
        let log = MainThreadLog()
        let coordinator = coordinator { _ in
            log.record(Thread.isMainThread)
            return .success("TEAM123456")
        }
        coordinator.arm()
        _ = await coordinator.handle(try callback())
        #expect(log.all == [false])
    }

    @Test func unsolicitedAndMalformedCallbacksNeverReachTheValidator() async throws {
        let log = MainThreadLog()
        let coordinator = coordinator { _ in log.record(false); return .success("T") }
        #expect(await coordinator.handle(try callback()) == .ignored(.notPending))
        coordinator.arm()
        let bad = try #require(URL(string: "appwright://certificate?password=x"))
        #expect(await coordinator.handle(bad) == .rejected(.decode(.missingCertificate)))
        #expect(log.all.isEmpty)
        #expect(!coordinator.isImporting)
    }

    @Test func aRejectedValidationKeepsTheStoreAndEndsImporting() async throws {
        let store = MemoryStore()
        let coordinator = coordinator(store: store) { _ in .failure(.openP12) }
        coordinator.arm()
        #expect(await coordinator.handle(try callback()) == .rejected(.openP12))
        #expect(store.current == nil)
        #expect(!coordinator.isImporting)
    }

    // MARK: p12 file import

    final class CallLog: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func hit() { lock.withLock { count += 1 } }
        var calls: Int { lock.withLock { count } }
    }

    func fileCoordinator(store: MemoryStore = MemoryStore(), log: CallLog = CallLog()) -> CertificateImportCoordinator {
        let validator = SigningCertificateValidator { certificate in
            log.hit()
            return SigningCertificateValidatorTests.signerReader(certificate)
        }
        return coordinator(store: store) { validator.validate($0) }
    }

    @Test func aValidP12FileIsImported() async {
        let store = MemoryStore()
        let outcome = await fileCoordinator(store: store)
            .importFile(SideStoreCertificateFixture.p12, password: SideStoreCertificateFixture.password)
        #expect(outcome == .imported(teamId: SideStoreCertificateFixture.teamId))
        #expect(store.current == ImportedCertificate(p12: SideStoreCertificateFixture.p12,
                                                     password: SideStoreCertificateFixture.password))
    }

    @Test func aWrongPasswordIsRejectedAndTheStoreKeepsItsCertificate() async throws {
        let store = MemoryStore()
        let old = ImportedCertificate(p12: Data([7]), password: "old")
        store.current = old
        let outcome = await fileCoordinator(store: store).importFile(SideStoreCertificateFixture.p12, password: "wrong")
        #expect(outcome == .rejected(.openP12))
        #expect(store.current == old)
        let message = try #require(CertificateImportRejection.openP12.errorDescription)
        #expect(message == "Wrong password, or the file is damaged. Your current certificate is unchanged.")
    }

    @Test func anEmptyPasswordIsPassedToTheSigner() async {
        let seen = PasswordLog()
        let coordinator = coordinator { certificate in seen.record(certificate.password); return .success("T") }
        _ = await coordinator.importFile(SideStoreCertificateFixture.p12, password: "")
        #expect(seen.all == [""])
    }

    final class PasswordLog: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func record(_ value: String) { lock.withLock { values.append(value) } }
        var all: [String] { lock.withLock { values } }
    }

    @Test(arguments: [
        Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0x0d]),
        Data("just some text, not a certificate".utf8),
        Data(),
    ])
    func aFileThatIsNotAP12NeverReachesTheValidator(_ bytes: Data) async {
        let log = CallLog()
        let store = MemoryStore()
        let outcome = await fileCoordinator(store: store, log: log).importFile(bytes, password: "pw")
        #expect(outcome == .rejected(.notP12))
        #expect(log.calls == 0)
        #expect(store.current == nil)
    }

    @Test func aFileOverTheSizeCapIsRejectedBeforeValidation() async {
        let log = CallLog()
        let oversized = Data(repeating: 0x30, count: CertificateImportCoordinator.maxFileSize + 1)
        #expect(await fileCoordinator(log: log).importFile(oversized, password: "pw") == .rejected(.fileTooLarge))
        #expect(log.calls == 0)
    }

    @Test func disarmingCancelsAPendingCallbackImport() async throws {
        let coordinator = fileCoordinator()
        coordinator.arm()
        coordinator.disarm()
        #expect(await coordinator.handle(SideStoreCertificateFixture.callbackURL()) == .ignored(.notPending))
    }

    @Test func importingAFileDisarmsAPendingCallbackImport() async throws {
        let coordinator = fileCoordinator()
        coordinator.arm()
        _ = await coordinator.importFile(SideStoreCertificateFixture.p12, password: SideStoreCertificateFixture.password)
        #expect(!coordinator.isPending)
        #expect(await coordinator.handle(SideStoreCertificateFixture.callbackURL()) == .ignored(.notPending))
    }

    @Test func fileRejectionsNeverMentionThePasswordOrBase64() async throws {
        let password = "hunter2-very-secret"
        let b64 = SideStoreCertificateFixture.base64.prefix(24).description
        for rejection in [CertificateImportRejection.openP12, .notP12, .fileTooLarge, .teamId] {
            let text = [rejection.errorDescription, rejection.stage, String(reflecting: rejection)].compactMap { $0 }.joined()
            #expect(!text.contains(password))
            #expect(!text.contains(b64))
        }
        let outcome = await fileCoordinator().importFile(SideStoreCertificateFixture.p12, password: password)
        #expect(!String(describing: outcome).contains(password))
    }

    struct ShapeCase: Sendable {
        let header: [UInt8]
        let padding: Int
        let expected: Bool
    }

    @Test(arguments: [
        ShapeCase(header: [0x30, 0x82, 0x01, 0x00, 0x02, 0x01, 0x03], padding: 256, expected: true),
        ShapeCase(header: [0x30, 0x10, 0x02, 0x01, 0x03], padding: 14, expected: true),
        ShapeCase(header: [0x30, 0x82, 0x01, 0x00, 0x02, 0x01, 0x02], padding: 256, expected: false),
        ShapeCase(header: [0x31, 0x10, 0x02, 0x01, 0x03], padding: 14, expected: false),
        ShapeCase(header: [0x30, 0x82, 0xff, 0xff, 0x02, 0x01, 0x03], padding: 0, expected: false),
    ])
    func pfxShapeIsADerSequenceStartingWithVersionThree(_ c: ShapeCase) {
        let bytes = Data(c.header) + Data(repeating: 0, count: c.padding)
        #expect(PFXShape.looksLikePFX(bytes) == c.expected)
    }

    @Test func theSideStoreFixtureLooksLikeAPFX() {
        #expect(PFXShape.looksLikePFX(SideStoreCertificateFixture.p12))
    }
}
