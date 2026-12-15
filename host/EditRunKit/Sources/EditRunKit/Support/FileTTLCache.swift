import Foundation
import CryptoKit

/// One JSON file per key, named by the key's SHA-256 so a model-supplied key never reaches the file system. Expired,
/// corrupt and mismatched entries are misses and are deleted. Lives in Caches; the OS may purge it.
public struct FileTTLCache<Value: Codable & Sendable>: @unchecked Sendable {
    private struct Entry: Codable { let key: String; let storedAt: Date; let value: Value }

    private let directory: URL
    private let clock: @Sendable () -> Date
    private let ttl: TimeInterval

    public init(directory: URL, ttl: TimeInterval, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory; self.ttl = ttl; self.clock = clock
        sweep()
    }

    /// Deletes expired and unreadable entries, once per cache, so entries nobody asks for again don't pile up.
    private func sweep() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url), let entry = try? JSONDecoder().decode(Entry.self, from: data),
                  clock().timeIntervalSince(entry.storedAt) <= ttl
            else { try? FileManager.default.removeItem(at: url); continue }
        }
    }

    public static func fileName(for key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    private func file(for key: String) -> URL { directory.appendingPathComponent(Self.fileName(for: key)) }

    public func get(_ key: String) -> Value? {
        let url = file(for: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.key == key, clock().timeIntervalSince(entry.storedAt) <= ttl
        else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return entry.value
    }

    public func put(_ key: String, _ value: Value) {
        guard let data = try? JSONEncoder().encode(Entry(key: key, storedAt: clock(), value: value)) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(for: key), options: .atomic)
    }
}
