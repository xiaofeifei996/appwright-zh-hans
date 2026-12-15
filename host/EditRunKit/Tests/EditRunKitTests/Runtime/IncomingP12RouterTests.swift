import Testing
import Foundation
@testable import EditRunKit

@MainActor
@Suite struct IncomingP12RouterTests {
    struct Boom: Error {}

    final class Removed {
        var urls: [URL] = []
    }

    func router(owned: [URL] = [], removed: Removed = Removed(),
                read: @escaping IncomingP12Router.Read = { _ in Data("pfx".utf8) }) -> IncomingP12Router {
        IncomingP12Router(ownedFolders: owned, read: read, remove: { removed.urls.append($0) })
    }

    func file(_ name: String, in folder: String = "/var/mobile/Documents") -> URL {
        URL(fileURLWithPath: "\(folder)/\(name)")
    }

    @Test(arguments: ["cert.p12", "CERT.P12", "signing.pfx", "My Cert.PFX"])
    func claimsP12AndPfxFiles(_ name: String) {
        #expect(IncomingP12Router.claims(file(name)))
    }

    @Test(arguments: ["project.zip", "notes.txt", "p12"])
    func leavesOtherFilesAlone(_ name: String) {
        #expect(!IncomingP12Router.claims(file(name)))
    }

    @Test func leavesNonFileURLsAlone() throws {
        #expect(!IncomingP12Router.claims(try #require(URL(string: "appwright://certificate?cert=x.p12"))))
        #expect(!IncomingP12Router.claims(try #require(URL(string: "https://example.com/a.p12"))))
    }

    @Test func handleReturnsWhetherItClaimedTheURL() {
        let router = router()
        #expect(router.handle(file("a.p12")))
        #expect(!router.handle(file("a.zip")))
    }

    @Test func receivePublishesAMislabelledFileTheInAppPickerChose() async {
        let router = router()
        await router.receive(file("Certificates.data"))
        #expect(router.incoming?.name == "Certificates.data")
        #expect(router.notice == nil)
    }

    @Test func aReadFileBecomesTheIncomingImportWithItsName() async {
        let router = router()
        await router.receive(file("Team Cert.p12"))
        #expect(router.incoming?.name == "Team Cert.p12")
        #expect(router.incoming?.data == Data("pfx".utf8))
        #expect(router.notice == nil)
    }

    @Test func aRejectionShowsItsOwnMessage() async {
        let router = router(read: { _ in throw CertificateImportRejection.fileTooLarge })
        await router.receive(file("big.p12"))
        #expect(router.incoming == nil)
        #expect(router.notice == CertificateImportRejection.fileTooLarge.localizedDescription)
    }

    @Test func anUnreadableFileShowsAGenericMessage() async {
        let router = router(read: { _ in throw Boom() })
        await router.receive(file("gone.p12"))
        #expect(router.incoming == nil)
        #expect(router.notice?.hasPrefix("Couldn't read that file: ") == true)
    }

    @Test func aCopyInAnAppFolderIsDeletedOnceRead() async {
        let removed = Removed()
        let router = router(owned: [URL(fileURLWithPath: "/var/mobile/Documents/Inbox")], removed: removed)
        let copy = file("cert.p12", in: "/var/mobile/Documents/Inbox")
        await router.receive(copy)
        #expect(removed.urls == [copy])
    }

    @Test func aCopyIsDeletedEvenWhenReadingItFails() async {
        let removed = Removed()
        let router = router(owned: [URL(fileURLWithPath: "/var/mobile/Documents/Inbox")], removed: removed,
                            read: { _ in throw Boom() })
        let copy = file("cert.p12", in: "/var/mobile/Documents/Inbox")
        await router.receive(copy)
        #expect(removed.urls == [copy])
    }

    @Test func aFileOpenedInPlaceIsNeverDeleted() async {
        let removed = Removed()
        let router = router(owned: [URL(fileURLWithPath: "/var/mobile/Documents/Inbox")], removed: removed)
        await router.receive(file("cert.p12", in: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs"))
        await router.receive(file("cert.p12", in: "/var/mobile/Documents"))
        #expect(removed.urls.isEmpty)
    }

    @Test func aFolderWithTheSamePrefixIsNotTreatedAsOwned() async {
        let removed = Removed()
        let router = router(owned: [URL(fileURLWithPath: "/var/mobile/Documents/Inbox")], removed: removed)
        await router.receive(file("cert.p12", in: "/var/mobile/Documents/Inbox-keep"))
        #expect(removed.urls.isEmpty)
    }

    @Test func aNewFileReplacesTheOneStillWaiting() async {
        let router = router(read: { Data($0.lastPathComponent.utf8) })
        await router.receive(file("first.p12"))
        await router.receive(file("second.p12"))
        #expect(router.incoming?.name == "second.p12")
    }

    @Test func clearingDropsTheBytes() async {
        let router = router()
        await router.receive(file("a.p12"))
        router.clear()
        #expect(router.incoming == nil)
    }

    @Test func clearingDropsTheNotice() async {
        let router = router(read: { _ in throw Boom() })
        await router.receive(file("a.p12"))
        router.clear()
        #expect(router.notice == nil)
    }

    /// Reads that finish when the test says so, to put completions in any order.
    final class HeldReads: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [String: CheckedContinuation<Data, Error>] = [:]

        func read(_ url: URL) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { held[url.lastPathComponent] = continuation }
            }
        }

        var count: Int { lock.withLock { held.count } }

        func finish(_ name: String, _ result: Result<Data, Error>) {
            let continuation = lock.withLock { held.removeValue(forKey: name) }
            continuation?.resume(with: result)
        }
    }

    func startBoth(_ router: IncomingP12Router, _ reads: HeldReads, _ first: URL, _ second: URL) async -> (Task<Void, Never>, Task<Void, Never>) {
        let a = Task { await router.receive(first) }
        let b = Task { await router.receive(second) }
        while reads.count < 2 { await Task.yield() }
        return (a, b)
    }

    @Test func anOlderSlowReadNeverReplacesANewerFile() async {
        let reads = HeldReads()
        let router = router(read: reads.read)
        let (older, newer) = await startBoth(router, reads, file("older.p12"), file("newer.p12"))
        reads.finish("newer.p12", .success(Data("new".utf8)))
        await newer.value
        reads.finish("older.p12", .success(Data("old".utf8)))
        await older.value
        #expect(router.incoming?.name == "newer.p12")
    }

    @Test func anOlderFailingReadDoesNotRaiseANoticeOverANewerFile() async {
        let reads = HeldReads()
        let router = router(read: reads.read)
        let (older, newer) = await startBoth(router, reads, file("older.p12"), file("newer.p12"))
        reads.finish("newer.p12", .success(Data("new".utf8)))
        await newer.value
        reads.finish("older.p12", .failure(Boom()))
        await older.value
        #expect(router.incoming?.name == "newer.p12")
        #expect(router.notice == nil)
    }

    @Test func aStaleReadStillDeletesItsOwnedCopy() async {
        let reads = HeldReads()
        let removed = Removed()
        let router = router(owned: [URL(fileURLWithPath: "/var/mobile/Documents/Inbox")], removed: removed, read: reads.read)
        let staleCopy = file("older.p12", in: "/var/mobile/Documents/Inbox")
        let (older, newer) = await startBoth(router, reads, staleCopy, file("newer.p12"))
        reads.finish("newer.p12", .success(Data()))
        await newer.value
        reads.finish("older.p12", .success(Data()))
        await older.value
        #expect(removed.urls == [staleCopy])
    }

    @Test func clearingAnIDLeavesANewerFileAlone() async {
        let router = router(read: { Data($0.lastPathComponent.utf8) })
        await router.receive(file("first.p12"))
        let firstID = router.incoming!.id
        await router.receive(file("second.p12"))
        router.clear(firstID)
        #expect(router.incoming?.name == "second.p12")
        router.clear(router.incoming!.id)
        #expect(router.incoming == nil)
    }

    @Test func dismissingANoticeLeavesAFileThatArrivedSince() async {
        let router = router(read: { if $0.lastPathComponent == "bad.p12" { throw Boom() }; return Data() })
        await router.receive(file("bad.p12"))
        await router.receive(file("good.p12"))
        router.dismissNotice()
        #expect(router.incoming?.name == "good.p12")
    }
}
