import Testing
import Foundation
@testable import EditRunKit

@Suite struct CertificateKeychainTests {
    final class FakeKeychainItems: KeychainItems, @unchecked Sendable {
        struct WriteFailed: Error {}
        var items: [String: Data] = [:]
        var failingWriteAccounts: Set<String> = []
        /// Runs after a read returns, while the caller is still mid-transaction.
        var afterRead: (@Sendable (String) -> Void)?
        let lockIdentifier: String
        private let state = NSLock()
        init(lockIdentifier: String = UUID().uuidString) { self.lockIdentifier = lockIdentifier }
        func read(account: String) throws -> Data? {
            let value = state.withLock { items[account] }
            afterRead?(account)
            return value
        }
        func write(account: String, data: Data) throws {
            if failingWriteAccounts.contains(account) { throw WriteFailed() }
            state.withLock { items[account] = data }
        }
        func remove(account: String) throws { state.withLock { items[account] = nil } }
    }

    let cert = ImportedCertificate(p12: Data([1, 2, 3]), password: "pw")
    let other = ImportedCertificate(p12: Data([9, 9]), password: "new")

    func encoded(_ c: ImportedCertificate, via items: FakeKeychainItems) throws -> Data {
        let scratch = FakeKeychainItems()
        try CertificateKeychain(items: scratch).save(c)
        return try #require(scratch.items["signing"])
    }

    @Test func legacyItemMigratesToTheNeutralAccount() throws {
        let items = FakeKeychainItems()
        items.items["sidestore"] = try encoded(cert, via: items)
        let keychain = CertificateKeychain(items: items)
        #expect(try keychain.load() == cert)
        #expect(items.items["signing"] != nil)
        #expect(items.items["sidestore"] == nil)
        #expect(try keychain.load() == cert)
    }

    @Test func neutralItemWinsAndLegacyIsRemoved() throws {
        let items = FakeKeychainItems()
        items.items["sidestore"] = try encoded(cert, via: items)
        items.items["signing"] = try encoded(other, via: items)
        #expect(try CertificateKeychain(items: items).load() == other)
        #expect(items.items["sidestore"] == nil)
    }

    @Test func nothingStoredLoadsNil() throws {
        #expect(try CertificateKeychain(items: FakeKeychainItems()).load() == nil)
    }

    @Test func failedMigrationWriteStillReturnsTheCertificateAndKeepsLegacy() throws {
        let items = FakeKeychainItems()
        items.items["sidestore"] = try encoded(cert, via: items)
        items.failingWriteAccounts = ["signing"]
        #expect(try CertificateKeychain(items: items).load() == cert)
        #expect(items.items["sidestore"] != nil)
        #expect(items.items["signing"] == nil)
    }

    @Test func deleteRemovesBothAccountsSoNothingMigratesBack() throws {
        let items = FakeKeychainItems()
        items.items["sidestore"] = try encoded(cert, via: items)
        items.items["signing"] = try encoded(other, via: items)
        let keychain = CertificateKeychain(items: items)
        try keychain.delete()
        #expect(items.items.isEmpty)
        #expect(try keychain.load() == nil)
    }

    @Test func saveWritesTheNeutralAccountOnly() throws {
        let items = FakeKeychainItems()
        try CertificateKeychain(items: items).save(cert)
        #expect(Set(items.items.keys) == ["signing"])
        #expect(try CertificateKeychain(items: items).load() == cert)
    }

    @Test func corruptLegacyItemThrowsAndIsNotDeleted() throws {
        let items = FakeKeychainItems()
        items.items["sidestore"] = Data("not a plist".utf8)
        #expect(throws: CertificateKeychain.CorruptItem.self) { try CertificateKeychain(items: items).load() }
        #expect(items.items["sidestore"] != nil)
        #expect(items.items["signing"] == nil)
    }

    // MARK: concurrent transactions

    /// Runs `operation` on another thread while `load` is paused right after reading the legacy item (the window
    /// where a migration holds a stale copy). Returns once both finish. With no lock the operation completes inside
    /// the window; with one it waits for the load, so the wait below times out and the load carries on.
    func interleaved(with operation: @escaping @Sendable (CertificateKeychain) throws -> Void,
                     over items: FakeKeychainItems) throws {
        let operationRunning = DispatchGroup()
        let keychain = CertificateKeychain(items: items)
        let other = CertificateKeychain(items: items)
        nonisolated(unsafe) var didPause = false
        items.afterRead = { account in
            guard account == "sidestore", !didPause else { return }
            didPause = true
            operationRunning.enter()
            Thread.detachNewThread { try? operation(other); operationRunning.leave() }
            _ = operationRunning.wait(timeout: .now() + 0.05)
        }
        _ = try keychain.load()
        items.afterRead = nil
        operationRunning.wait() // joins the operation (immediately when it already finished)
    }

    @Test func aSaveDuringMigrationKeepsTheNewCertificate() throws {
        let items = FakeKeychainItems(lockIdentifier: "save-race")
        items.items["sidestore"] = try encoded(cert, via: items)
        let replacement = other
        try interleaved(with: { try $0.save(replacement) }, over: items)
        #expect(try CertificateKeychain(items: items).load() == other)
    }

    @Test func aDeleteDuringMigrationLeavesNothing() throws {
        let items = FakeKeychainItems(lockIdentifier: "delete-race")
        items.items["sidestore"] = try encoded(cert, via: items)
        try interleaved(with: { try $0.delete() }, over: items)
        #expect(items.items.isEmpty)
        #expect(try CertificateKeychain(items: items).load() == nil)
    }
}
