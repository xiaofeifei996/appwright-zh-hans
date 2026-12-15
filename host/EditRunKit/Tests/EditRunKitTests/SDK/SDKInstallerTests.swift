import Foundation
import Testing
@testable import EditRunKit

@Suite struct SDKInstallerTests {
    private struct Session: AppleSessionProvider {
        func downloadCookie() async throws -> AppleDownloadCookie { AppleDownloadCookie(name: "ADCDownloadAuth", value: "test-cookie")! }
    }
    private struct Bytes: SDKIndexSource { let data: Data; func bytes() async throws -> Data { data } }
    private struct Space: FreeSpaceProvider { let bytes: Int; func availableBytes(at url: URL) throws -> Int { bytes } }

    private let dir: TempDir
    private let index: SDKIndex
    private let xip: Data
    private let pin: SDKCatalog.Pin
    private var sdkRoot: URL { dir.url.appendingPathComponent("Application Support/SDK") }
    private var bundle: URL { dir.url.appendingPathComponent("App.app") }

    init() throws {
        dir = try TempDir("installer")
        index = try SDKIndex.decode(SDKFixture.indexBytes())
        xip = try SDKFixture.xip()
        pin = SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: "99.0", indexSHA256: try SDKFixture.indexSHA256(), resourceName: "sample-index")
    }

    private func installer(_ transport: any RangeTransport, freeSpace: Int = 1 << 40) throws -> SDKInstaller {
        SDKInstaller(loader: SDKIndexLoader(bundled: Bytes(data: try SDKFixture.indexBytes()), remote: nil, pin: pin),
                     session: Session(), transport: transport, sdkRoot: sdkRoot, freeSpace: Space(bytes: freeSpace),
                     config: SDKDownloadConfig(concurrency: 4, retry: RetryPolicy(delays: [])))
    }

    private func locator() -> SDKLocator {
        SDKLocator(sdkRoot: sdkRoot, bundleResources: bundle, catalog: SDKCatalog.Catalog(pins: [pin]))
    }

    @Test func endToEndFixtureInstallsVerifiedTree() async throws {
        try await installer(FixtureTransport(data: xip)).start()
        let root = sdkRoot.appendingPathComponent("iphoneos-99.0")
        for file in index.files {
            let data = try Data(contentsOf: root.appendingPathComponent(file.path))
            #expect(sha256Hex(data) == file.sha256, "\(file.path)")
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent("usr/lib/current").path) == "swift")
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("usr/lib/swiftlink/shims").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: sdkRoot.path) == ["iphoneos-99.0"])
        let leftovers = (FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] ?? [])
        #expect(!leftovers.contains { $0.hasSuffix(".part") || $0.hasSuffix(StagingArea.journalName) })
    }

    @Test func resumesAfterInterruptionWithoutRefetchingDoneChunks() async throws {
        let plan = FetchPlan.make(index: index, journal: InstallJournal())
        let first = plan[0]
        let big = try #require(first.files.first { $0.path.hasSuffix("Big.h") })
        let middle = index.dataEnd(of: big)! - big.size! / 2
        let inside = try #require(first.chunks.first { $0.uoff <= middle && middle < $0.uoff + $0.ulen && $0.raw })
        let dropping = FixtureTransport(data: xip, drops: [first.byteRange.lowerBound: inside.off - first.byteRange.lowerBound + (middle - inside.uoff)])
        await #expect(throws: SDKDownloadError.offline) { try await installer(dropping).start() }

        let staging = StagingArea(sdkRoot: sdkRoot, sdkName: "iphoneos", sdkVersion: "99.0", fileSystem: LocalFileSystem())
        let journal = try staging.loadJournal()
        #expect(journal.completed.contains("SDKSettings.json"))
        #expect(!journal.completed.contains(big.path))

        let second = FixtureTransport(data: xip)
        try await installer(second).start()
        let ranges = await second.ranges
        let expected = FetchPlan.make(index: index, journal: journal).map(\.byteRange)
        #expect(Set(ranges) == Set(expected))
        let resumed = try #require(ranges.first { first.byteRange.contains($0.lowerBound) })
        #expect(resumed.lowerBound == index.chunks.first { $0.i == big.chunk }!.off, "restarts at the chunk holding Big.h's header")
        #expect(resumed.lowerBound > first.byteRange.lowerBound)
        if case .installed = locator().status(for: "iphoneos") {} else { Issue.record("not installed after resume") }
    }

    private func installer(building: Flag) throws -> SDKInstaller {
        SDKInstaller(loader: SDKIndexLoader(bundled: Bytes(data: try SDKFixture.indexBytes()), remote: nil, pin: pin),
                     session: Session(), transport: FixtureTransport(data: xip), sdkRoot: sdkRoot,
                     freeSpace: Space(bytes: 1 << 40), config: SDKDownloadConfig(concurrency: 4, retry: RetryPolicy(delays: [])),
                     toolchain: ToolchainGate(isBusy: { building.value },
                                              runExclusive: { body in if building.value { return false }; body(); return true }))
    }

    @Test func deletingDuringABuildIsRefusedAndLeavesTheSDKIntact() async throws {
        let building = Flag(false)
        let installer = try installer(building: building)
        try await installer.start()

        building.value = true
        await #expect(throws: SDKDeleteError.buildInProgress) { try await installer.delete() }

        guard case .installed = locator().status(for: "iphoneos") else { Issue.record("the SDK was touched"); return }
        let root = sdkRoot.appendingPathComponent("iphoneos-99.0")
        for file in index.files {
            #expect(sha256Hex(try Data(contentsOf: root.appendingPathComponent(file.path))) == file.sha256, "\(file.path)")
        }
    }

    @Test func deletingWithNoBuildRunningRemovesTheSDK() async throws {
        let installer = try installer(building: Flag(false))
        try await installer.start()

        try await installer.delete()

        #expect(locator().status(for: "iphoneos") == .missing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: sdkRoot.path).isEmpty, "nothing left, trash included")
    }

    /// The fixture SDK re-labelled as another version: its own index bytes, sha256 and pin.
    private func secondVersion(_ version: String) throws -> (pin: SDKCatalog.Pin, indexBytes: Data) {
        var doc = try #require(try JSONSerialization.jsonObject(with: SDKFixture.indexBytes()) as? [String: Any])
        doc["sdkVersion"] = version
        let bytes = try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys])
        return (SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: version, indexSHA256: sha256Hex(bytes), resourceName: "iphoneos-\(version)"), bytes)
    }

    private func installer(for second: (pin: SDKCatalog.Pin, indexBytes: Data), building: Flag = Flag(false), freeSpace: Int = 1 << 40) -> SDKInstaller {
        SDKInstaller(loader: SDKIndexLoader(bundled: Bytes(data: second.indexBytes), remote: nil, pin: second.pin),
                     session: Session(), transport: FixtureTransport(data: xip), sdkRoot: sdkRoot,
                     freeSpace: Space(bytes: freeSpace), config: SDKDownloadConfig(concurrency: 4, retry: RetryPolicy(delays: [])),
                     toolchain: ToolchainGate(isBusy: { building.value },
                                              runExclusive: { body in if building.value { return false }; body(); return true }))
    }

    private func bothVersionsLocator(_ second: SDKCatalog.Pin) -> SDKLocator {
        SDKLocator(sdkRoot: sdkRoot, bundleResources: bundle, catalog: SDKCatalog.Catalog(pins: [pin, second]))
    }

    @Test func installingASecondVersionKeepsTheFirst() async throws {
        let second = try secondVersion("99.1")
        try await installer(FixtureTransport(data: xip)).start()
        try await installer(for: second).start()

        let names = try FileManager.default.contentsOfDirectory(atPath: sdkRoot.path).sorted()
        #expect(names == ["iphoneos-99.0", "iphoneos-99.1"])
        for name in names {
            #expect(FileManager.default.fileExists(atPath: sdkRoot.appendingPathComponent(name).appendingPathComponent(StagingArea.manifestName).path))
        }
        #expect(bothVersionsLocator(second.pin).installedVersions(sdkName: "iphoneos") == ["99.1", "99.0"])
    }

    @Test func deletingOneVersionLeavesTheOther() async throws {
        let second = try secondVersion("99.1")
        let first = try installer(building: Flag(false))
        try await first.start()
        let other = installer(for: second)
        try await other.start()

        try await other.delete()

        #expect(bothVersionsLocator(second.pin).installedVersions(sdkName: "iphoneos") == ["99.0"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: sdkRoot.path) == ["iphoneos-99.0"], "no trash left")
    }

    @Test func deletingWhileABuildRunsTouchesNeitherVersion() async throws {
        let second = try secondVersion("99.1")
        let building = Flag(false)
        try await installer(building: building).start()
        let other = installer(for: second, building: building)
        try await other.start()

        building.value = true
        await #expect(throws: SDKDeleteError.buildInProgress) { try await other.delete() }

        #expect(bothVersionsLocator(second.pin).installedVersions(sdkName: "iphoneos") == ["99.1", "99.0"])
    }

    @Test func theStorageCheckOfASecondDownloadCountsOnlyThatDownload() async throws {
        let second = try secondVersion("99.1")
        try await installer(FixtureTransport(data: xip)).start()
        let download = FetchPlan.make(index: index, journal: InstallJournal()).reduce(0) { $0 + $1.byteCount }
        try await installer(for: second, freeSpace: download * 3 / 2).start()  // exactly what one download needs
        #expect(bothVersionsLocator(second.pin).installedVersions(sdkName: "iphoneos") == ["99.1", "99.0"])
    }

    @Test func locatorReportsMissingThenInstalled() async throws {
        #expect(locator().status(for: "iphoneos") == .missing)
        #expect(throws: SDKLocatorError.notInstalled("iphoneos")) { try locator().sdkPath(for: "iphoneos") }
        try await installer(FixtureTransport(data: xip)).start()
        let installed = sdkRoot.appendingPathComponent("iphoneos-99.0")
        #expect(locator().status(for: "iphoneos") == .installed(installed, version: "99.0", bytes: index.totals.installedBytes))
        #expect(try locator().sdkPath(for: "iphoneos") == installed.path)
    }

    @Test func locatorReportsAnInstallThatNoLongerMatchesTheIndexAsOutdated() throws {
        let old = sdkRoot.appendingPathComponent("iphoneos-99.0")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let manifest = SDKManifest(sdkName: "iphoneos", sdkVersion: "99.0", indexSHA256: String(repeating: "b", count: 64), files: 1, installedBytes: 1)
        try JSONEncoder().encode(manifest).write(to: old.appendingPathComponent(StagingArea.manifestName))
        #expect(locator().status(for: "iphoneos") == .outdated(version: "99.0"))
    }

    @Test func locatorFallsBackToABundledDeviceSDKAndAlwaysUsesTheBundledSimulatorSDK() throws {
        for name in ["iphoneos", "iphonesimulator"] {
            try FileManager.default.createDirectory(at: bundle.appendingPathComponent("SDK/\(name)"), withIntermediateDirectories: true)
        }
        #expect(try locator().sdkPath(for: "iphoneos") == bundle.appendingPathComponent("SDK/iphoneos").path)
        #expect(try locator().sdkPath(for: "iphonesimulator") == bundle.appendingPathComponent("SDK/iphonesimulator").path)
    }

    @Test func insufficientStorageFailsBeforeFetching() async throws {
        let transport = FixtureTransport(data: xip)
        let download = FetchPlan.make(index: index, journal: InstallJournal()).reduce(0) { $0 + $1.byteCount }
        await #expect(throws: SDKDownloadError.insufficientStorage(needed: download * 3 / 2, available: 10)) {
            try await installer(transport, freeSpace: 10).start()
        }
        #expect(await transport.calls == 0)
    }

    @Test func reportsProgressUpToTheDownloadTotal() async throws {
        let installer = try installer(FixtureTransport(data: xip))
        let collected = Task { var last: SDKInstaller.Progress?; for await p in installer.progress { last = p }; return last }
        try await installer.start()
        let last = await collected.value
        #expect(last == SDKInstaller.Progress(completedBytes: index.totals.downloadBytes, totalBytes: index.totals.downloadBytes, phase: .installed))
    }

    @Test func cancelDiscardsStagingAndDeleteRemovesTheSDK() async throws {
        let first = FetchPlan.make(index: index, journal: InstallJournal())[0]
        let dropping = FixtureTransport(data: xip, drops: [first.byteRange.lowerBound: 10])
        let interrupted = try installer(dropping)
        await #expect(throws: SDKDownloadError.self) { try await interrupted.start() }
        try await interrupted.cancel()
        #expect(try FileManager.default.contentsOfDirectory(atPath: sdkRoot.path).isEmpty)
        let second = try installer(FixtureTransport(data: xip))
        try await second.start()
        try await second.delete()
        #expect(locator().status(for: "iphoneos") == .missing)
    }
}

/// A thread-safe Bool for closures that tests flip.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
