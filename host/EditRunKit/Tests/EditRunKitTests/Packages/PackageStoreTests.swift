import Foundation
import Testing
@testable import EditRunKit

/// Writes `files` (relative path → text) below a fresh directory and returns it.
func makePackageTree(_ files: [String: String]) throws -> URL {
    let root = try makeScratchDirectory()
    for (path, text) in files {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    return root
}

/// A source whose archives are built in memory; counts how often each tag is downloaded.
final class FakePackageSource: PackageSource, @unchecked Sendable {
    private let lock = NSLock()
    var archives: [String: [UInt8]] = [:]
    private(set) var downloads: [String] = []
    var tagList: [PackageTag] = []
    var failure: PackageSourceError?

    func tags(of identity: PackageIdentity) async throws -> [PackageTag] { tagList }

    func archive(of identity: PackageIdentity, tag: PackageTag, to file: URL) async throws {
        lock.lock(); downloads.append("\(identity.id)@\(tag.name)"); lock.unlock()
        if let failure { throw failure }
        guard let bytes = archives[tag.name] else { throw PackageSourceError.notFound(identity) }
        try Data(bytes).write(to: file)
    }

    static func archive(_ files: [String: String], root: String, commit: String? = nil) -> [UInt8] {
        var tar = TarBuilder()
        if let commit { tar.addPax(["comment": commit], global: true) }
        tar.add("\(root)/", kind: .directory)
        for (path, text) in files.sorted(by: { $0.key < $1.key }) { tar.add("\(root)/\(path)", text) }
        return GzipBuilder.tarGz(tar.finished())
    }
}

private let identity = PackageIdentity(owner: "apple", repo: "swift-algorithms")
private func tag(_ name: String) -> PackageTag { PackageTag(name: name, version: SemanticVersion(tag: name)!, commit: nil) }

@Suite struct PackageSourceStoreTests {
    let root: URL
    init() throws { root = try makeScratchDirectory() }

    private func store() -> PackageSourceStore { PackageSourceStore(root: root.appendingPathComponent("Packages")) }

    @Test func existingEntryIsNilUntilTheDownloadCompletesAndNeverFetches() async throws {
        let source = FakePackageSource()
        source.archives["1.2.1"] = FakePackageSource.archive(["Package.swift": "// swift-tools-version:5.9"], root: "swift-algorithms-1.2.1", commit: nil)
        #expect(store().existingEntry(for: identity, tag: tag("1.2.1")) == nil)
        _ = try await store().ensure(identity, tag: tag("1.2.1"), from: source)
        #expect(store().existingEntry(for: identity, tag: tag("1.2.1")) != nil)
        #expect(source.downloads.count == 1)
    }

    @Test func fetchesExtractsAndMarksCompleteLast() async throws {
        let source = FakePackageSource()
        source.archives["1.2.1"] = FakePackageSource.archive(["Package.swift": "// swift-tools-version:5.9"], root: "swift-algorithms-1.2.1",
                                                             commit: "0123456789abcdef0123456789abcdef01234567")
        let entry = try await store().ensure(identity, tag: tag("1.2.1"), from: source)
        #expect(entry.directory.path.hasSuffix("Packages/apple/swift-algorithms/1.2.1"))
        #expect(FileManager.default.fileExists(atPath: entry.directory.appendingPathComponent("Package.swift").path))
        #expect(FileManager.default.fileExists(atPath: entry.directory.appendingPathComponent(".complete").path))
        #expect(entry.commit == "0123456789abcdef0123456789abcdef01234567")
    }

    @Test func aCompleteEntryIsNotFetchedAgainAndKeepsItsCommit() async throws {
        let source = FakePackageSource()
        source.archives["1.0.0"] = FakePackageSource.archive(["Package.swift": "x"], root: "r-1.0.0", commit: "abcdef1234567")
        _ = try await store().ensure(identity, tag: tag("1.0.0"), from: source)
        let second = try await store().ensure(identity, tag: tag("1.0.0"), from: source)
        #expect(source.downloads == ["apple/swift-algorithms@1.0.0"])
        #expect(second.commit == "abcdef1234567")
    }

    @Test func aMissingMarkerMeansFetchAgain() async throws {
        let source = FakePackageSource()
        source.archives["1.0.0"] = FakePackageSource.archive(["Package.swift": "x"], root: "r-1.0.0")
        let first = try await store().ensure(identity, tag: tag("1.0.0"), from: source)
        try FileManager.default.removeItem(at: first.directory.appendingPathComponent(".complete"))
        try "half".write(to: first.directory.appendingPathComponent("stale.txt"), atomically: true, encoding: .utf8)
        _ = try await store().ensure(identity, tag: tag("1.0.0"), from: source)
        #expect(source.downloads.count == 2)
        #expect(!FileManager.default.fileExists(atPath: first.directory.appendingPathComponent("stale.txt").path))
    }

    @Test func aBadArchiveLeavesNothingBehind() async throws {
        let source = FakePackageSource()
        source.archives["1.0.0"] = Array("not an archive".utf8)
        await #expect(throws: PackageArchiveError.self) { try await store().ensure(identity, tag: tag("1.0.0"), from: source) }
        let leftovers = FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] ?? []
        #expect(leftovers.filter { $0.hasSuffix(".complete") || $0.contains("1.0.0") }.isEmpty, "left \(leftovers)")
        let tmp = root.appendingPathComponent("Packages/.tmp")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []).isEmpty)
    }

    @Test func aSourceFailurePropagates() async {
        let source = FakePackageSource()
        source.failure = .rateLimited
        await #expect(throws: PackageSourceError.rateLimited) { try await store().ensure(identity, tag: tag("1.0.0"), from: source) }
    }

    @Test func differentTagsGetDifferentDirectories() async throws {
        let source = FakePackageSource()
        source.archives["1.0.0"] = FakePackageSource.archive(["a": "1"], root: "r")
        source.archives["v1.1.0"] = FakePackageSource.archive(["a": "2"], root: "r")
        let a = try await store().ensure(identity, tag: tag("1.0.0"), from: source)
        let b = try await store().ensure(identity, tag: tag("v1.1.0"), from: source)
        #expect(a.directory != b.directory)
        #expect(try String(contentsOf: b.directory.appendingPathComponent("a"), encoding: .utf8) == "2")
    }

    @Test func loadsTheManifestTheCompilerWouldPick() async throws {
        let source = FakePackageSource()
        let manifest = { (tools: String, name: String) in "// swift-tools-version:\(tools)\nimport PackageDescription\nlet package = Package(name: \"\(name)\")" }
        source.archives["1.0.0"] = FakePackageSource.archive([
            "Package.swift": manifest("5.5", "old"), "Package@swift-5.9.swift": manifest("5.9", "new"),
            "Package@swift-6.9.swift": manifest("6.4", "future"),
        ], root: "r")
        let entry = try await store().ensure(identity, tag: tag("1.0.0"), from: source)
        #expect(try store().manifest(in: entry.directory).name == "new")
    }

    @Test func aPackageWithoutAManifestIsRejected() async throws {
        let source = FakePackageSource()
        source.archives["1.0.0"] = FakePackageSource.archive(["README.md": "hi"], root: "r")
        let entry = try await store().ensure(identity, tag: tag("1.0.0"), from: source)
        #expect(throws: PackageManifestError.self) { try store().manifest(in: entry.directory) }
    }

    // MARK: Names that would leave the cache

    private func escapeAttempt(owner: String, repo: String, tag name: String) async throws -> (error: Error?, source: FakePackageSource) {
        let source = FakePackageSource()
        source.archives[name] = FakePackageSource.archive(["Package.swift": "// x"], root: "r-1.0.0")
        let outside = root.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let hostile = PackageTag(name: name, version: SemanticVersion(1, 0, 0), commit: nil)
        do { _ = try await store().ensure(PackageIdentity(owner: owner, repo: repo), tag: hostile, from: source) }
        catch { return (error, source) }
        return (nil, source)
    }

    @Test(arguments: [("..", "repo", "1.0.0"), ("o", "..", "1.0.0"), ("o/../..", "repo", "1.0.0"), ("o", "r/x", "1.0.0"),
                      ("o", "r", "../../../Documents"), ("o", "r", "1.0.0/../../x"), ("o", "r", "/etc"), ("", "r", "1.0.0"), ("o", "r", "")])
    func ensureRefusesANameThatCouldEscapeTheCacheBeforeTouchingTheDiskOrNetwork(owner: String, repo: String, tag: String) async throws {
        let attempt = try await escapeAttempt(owner: owner, repo: repo, tag: tag)
        #expect(attempt.error != nil, "ensure accepted \(owner)/\(repo)@\(tag)")
        #expect(attempt.source.downloads.isEmpty)
        let outside = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Documents").path)) ?? []
        #expect(outside.isEmpty, "wrote outside the cache: \(outside)")
        let escaped = FileManager.default.fileExists(atPath: root.appendingPathComponent("r").path)
            || FileManager.default.fileExists(atPath: root.appendingPathComponent("x").path)
        #expect(!escaped)
    }

    @Test func existingEntryNeverAnswersForANameThatCouldEscape() {
        let hostile = PackageTag(name: "../../../Documents", version: SemanticVersion(1, 0, 0), commit: nil)
        #expect(store().existingEntry(for: PackageIdentity(owner: "o", repo: "r"), tag: hostile) == nil)
        #expect(store().existingEntry(for: PackageIdentity(owner: "..", repo: "r"), tag: tag("1.0.0")) == nil)
    }

    @Test func ordinaryNamesStillWork() async throws {
        let source = FakePackageSource()
        source.archives["v1.2.3"] = FakePackageSource.archive(["Package.swift": "// x"], root: "r-1.2.3")
        let entry = try await store().ensure(PackageIdentity(owner: "Some-Owner", repo: "my.repo_2"), tag: tag("v1.2.3"), from: source)
        #expect(entry.directory.path.hasSuffix("some-owner/my.repo_2/v1.2.3"))
    }
}

@Suite struct PackageLicenseTests {
    private func license(_ text: String, file: String = "LICENSE") throws -> String? {
        PackageLicense.name(inDirectory: try makePackageTree([file: text]))
    }

    @Test func recognisesCommonLicenses() throws {
        #expect(try license("                                 Apache License\n                           Version 2.0, January 2004\n") == "Apache 2.0")
        #expect(try license("\n\nMIT License\n\nCopyright (c) 2020\n") == "MIT")
        #expect(try license("The MIT License (MIT)\n\nCopyright") == "MIT")
        #expect(try license("# BSD 3-Clause License\n\nCopyright") == "BSD 3-Clause")
        #expect(try license("BSD 2-Clause License") == "BSD 2-Clause")
        #expect(try license("Mozilla Public License Version 2.0\n==================================\n") == "MPL 2.0")
    }

    @Test func recognisesALicenseWithoutATitleByItsBody() throws {
        #expect(try license("Copyright (c) 2021 Someone\n\nPermission is hereby granted, free of charge, to any person obtaining a copy") == "MIT")
        #expect(try license("Copyright 2021 Someone\n\nRedistribution and use in source and binary forms, with or without\nmodification, are permitted provided that the following conditions are met:\n1. a\n2. b\n3. c") == "BSD 3-Clause")
    }

    @Test func unknownLicensesAreTheFirstLineTrimmedTo40Characters() throws {
        #expect(try license("Some Custom Terms\nmore") == "Some Custom Terms")
        let long = String(repeating: "x", count: 80)
        #expect(try license(long)?.count == 40)
    }

    @Test func findsTheFileUnderItsCommonNames() throws {
        for file in ["LICENSE.md", "LICENSE.txt", "COPYING", "License"] {
            #expect(try license("MIT License", file: file) == "MIT", "\(file)")
        }
    }

    @Test func noLicenseFileIsNil() throws {
        #expect(PackageLicense.name(inDirectory: try makePackageTree(["README.md": "x"])) == nil)
    }

}
