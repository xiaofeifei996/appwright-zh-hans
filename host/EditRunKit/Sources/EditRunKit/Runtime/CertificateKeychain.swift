import Foundation
import os

/// Raw Keychain access by account name; the host implements it over `SecItem*`.
public protocol KeychainItems: Sendable {
    /// Names the storage (the Keychain service). `CertificateKeychain` instances over the same identifier
    /// share one lock, so their load/save/delete transactions never interleave.
    var lockIdentifier: String { get }
    func read(account: String) throws -> Data?
    /// Creates or replaces the item.
    func write(account: String, data: Data) throws
    /// Removing a missing item is not an error.
    func remove(account: String) throws
}

/// The signing certificate (p12 + password) as one Keychain item, so the pair stays atomic. It lives under the
/// store-neutral account `signing`; an item an older build saved under `sidestore` moves there on first load.
/// This is the only place the certificate is persisted; it never logs or prints it.
///
/// Every operation is one transaction under a process-wide lock keyed by `KeychainItems.lockIdentifier`. Without
/// it a migrating `load` (read legacy, write neutral) could overwrite a newer `save` or resurrect a `delete`d item,
/// and the launcher and LiveContainer's provider both load.
public struct CertificateKeychain: CertificateStore, Sendable {
    public static let account = "signing"
    public static let legacyAccount = "sidestore"

    public struct CorruptItem: LocalizedError {
        public var errorDescription: String? { "The stored signing certificate is unreadable. Import it again." }
    }

    private let items: any KeychainItems

    public init(items: any KeychainItems) {
        self.items = items
    }

    private static let locks = OSAllocatedUnfairLock<[String: NSLock]>(initialState: [:])

    private func transaction<T>(_ body: () throws -> T) rethrows -> T {
        let lock = Self.locks.withLock { locks in
            if let existing = locks[items.lockIdentifier] { return existing }
            let created = NSLock()
            locks[items.lockIdentifier] = created
            return created
        }
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// Prefers the neutral item. A legacy item is returned even if copying it fails (and is then kept),
    /// and is removed only after the copy is written, so no failure loses the certificate.
    public func load() throws -> ImportedCertificate? {
        try transaction { try loadLocked() }
    }

    private func loadLocked() throws -> ImportedCertificate? {
        if let data = try items.read(account: Self.account) {
            let certificate = try Self.decode(data)
            try? items.remove(account: Self.legacyAccount)
            return certificate
        }
        guard let legacy = try items.read(account: Self.legacyAccount) else { return nil }
        let certificate = try Self.decode(legacy)
        if (try? items.write(account: Self.account, data: legacy)) != nil {
            try? items.remove(account: Self.legacyAccount)
        }
        return certificate
    }

    public func save(_ certificate: ImportedCertificate) throws {
        try transaction { try saveLocked(certificate) }
    }

    private func saveLocked(_ certificate: ImportedCertificate) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["p12": certificate.p12, "password": certificate.password], format: .binary, options: 0)
        try items.write(account: Self.account, data: data)
        try? items.remove(account: Self.legacyAccount)
    }

    /// Removes both accounts, so a removed certificate can't come back through migration.
    public func delete() throws {
        try transaction {
            try items.remove(account: Self.account)
            try items.remove(account: Self.legacyAccount)
        }
    }

    private static func decode(_ data: Data) throws -> ImportedCertificate {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let p12 = plist["p12"] as? Data, let password = plist["password"] as? String
        else { throw CorruptItem() }
        return ImportedCertificate(p12: p12, password: password)
    }
}
