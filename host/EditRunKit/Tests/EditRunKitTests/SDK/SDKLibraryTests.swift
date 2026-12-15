import Foundation
import Testing
@testable import EditRunKit

/// Several SDK versions behind one shared Apple session, one default and one set of prompts.
@MainActor @Suite struct SDKLibraryTests {
    private struct Bytes: SDKIndexSource { let data: Data; func bytes() async throws -> Data { data } }
    private struct Space: FreeSpaceProvider { func availableBytes(at url: URL) throws -> Int { 1 << 40 } }

    private struct Fake { let pin: SDKCatalog.Pin; let indexBytes: Data }

    private let dir: TempDir
    private let xip: Data
    private let first: Fake
    private let second: Fake
    private let cookie = AppleDownloadCookie(name: "ADCDownloadAuth", value: "test-cookie")!
    private var sdkRoot: URL { dir.url.appendingPathComponent("SDK") }

    init() throws {
        dir = try TempDir("library")
        xip = try SDKFixture.xip()
        first = try Self.fake("99.0")
        second = try Self.fake("99.1")
    }

    /// The fixture SDK re-labelled as `version`: its own index bytes, hash and pin.
    private static func fake(_ version: String) throws -> Fake {
        var doc = try #require(try JSONSerialization.jsonObject(with: SDKFixture.indexBytes()) as? [String: Any])
        doc["sdkVersion"] = version
        let bytes = try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys])
        return Fake(pin: SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: version, indexSHA256: sha256Hex(bytes), resourceName: "iphoneos-\(version)"), indexBytes: bytes)
    }

    private func library(transports: [String: any RangeTransport] = [:], toolchain: ToolchainGate = .unguarded,
                         projectsUsing: @escaping (String) -> [String] = { _ in [] },
                         awake: AwakeLog? = nil) -> SDKLibrary {
        let fakes = [first, second]
        let catalog = SDKCatalog.Catalog(pins: fakes.map(\.pin))
        let sdkRoot = sdkRoot, xip = xip
        return SDKLibrary(
            catalog: catalog,
            locator: SDKLocator(sdkRoot: sdkRoot, bundleResources: dir.url.appendingPathComponent("App.app"), catalog: catalog),
            buildPlatform: .device,
            defaults: SDKDefaults(storage: UserDefaults(suiteName: "library-\(UUID().uuidString)")!, catalog: catalog),
            makeInstaller: { pin, session in
                let fake = fakes.first { $0.pin == pin }!
                return SDKInstaller(loader: SDKIndexLoader(bundled: Bytes(data: fake.indexBytes), remote: nil, pin: pin), session: session,
                                    transport: transports[pin.sdkVersion] ?? FixtureTransport(data: xip), sdkRoot: sdkRoot, freeSpace: Space(),
                                    config: SDKDownloadConfig(concurrency: 2, retry: RetryPolicy(delays: [])), toolchain: toolchain)
            },
            loadSizes: { _ in nil }, projectsUsing: projectsUsing, setIdleTimerDisabled: { awake?.calls.append($0) })
    }

    private func model(_ library: SDKLibrary, _ version: String) -> SDKSetupModel {
        library.entries.first { $0.pin.sdkVersion == version }!.model
    }

    private func installBoth(_ library: SDKLibrary) async {
        library.signedIn(cookie)
        library.download("99.0"); await model(library, "99.0").settle()
        library.download("99.1"); await model(library, "99.1").settle()
    }

    private func isInstalled(_ library: SDKLibrary, _ version: String) -> Bool { library.isInstalled(version) }

    @Test func entriesListEveryCatalogVersionNewestFirst() {
        #expect(library().entries.map(\.pin.sdkVersion) == ["99.1", "99.0"])
    }

    @Test func twoVersionsDownloadIndependentlyWithTheirOwnProgress() async throws {
        let gate = GatedTransport(data: xip)
        let library = library(transports: ["99.0": gate])
        library.signedIn(cookie)

        library.download("99.0")
        await gate.waitForFirstCall()
        library.download("99.1")
        await model(library, "99.1").settle()

        #expect(isInstalled(library, "99.1"))
        guard case .downloading = model(library, "99.0").phase else { Issue.record("99.0 not downloading: \(model(library, "99.0").phase)"); return }
        #expect(model(library, "99.1").phase != model(library, "99.0").phase)

        await gate.open()
        await model(library, "99.0").settle()
        #expect(isInstalled(library, "99.0") && isInstalled(library, "99.1"))
    }

    @Test func oneSignInServesBothDownloads() async throws {
        let transport = FixtureTransport(data: xip)
        let library = library(transports: ["99.0": transport, "99.1": transport])

        library.download("99.0")
        #expect(library.isSigningIn)
        #expect(library.signInVersion == "99.0", "the sheet opens Apple's page for the version that asked")
        #expect(await transport.calls == 0, "nothing downloads before the sign-in finishes")

        library.signedIn(cookie)
        #expect(!library.isSigningIn)
        await model(library, "99.0").settle()
        #expect(isInstalled(library, "99.0"), "the download that asked for the sign-in starts after it")

        library.download("99.1")
        #expect(!library.isSigningIn, "the session is shared, so the second download doesn't ask again")
        await model(library, "99.1").settle()
        #expect(isInstalled(library, "99.1"))
    }

    @Test func everyDownloadWaitingForTheSignInStartsOnceItFinishes() async throws {
        let library = library()
        library.download("99.0")
        library.download("99.1")
        #expect(library.isSigningIn)
        #expect(library.signInVersion == "99.0", "the sheet opens for the first to ask")

        library.signedIn(cookie)
        await model(library, "99.0").settle()
        await model(library, "99.1").settle()
        #expect(isInstalled(library, "99.0") && isInstalled(library, "99.1"))
        #expect(library.signInVersion == nil)
    }

    @Test func cancellingTheSignInDropsEveryWaitingDownload() {
        let library = library()
        library.download("99.0")
        library.download("99.1")
        library.cancelSignIn()
        library.signedIn(cookie)
        #expect(!isInstalled(library, "99.0") && !isInstalled(library, "99.1"))
    }

    @Test func theScreenStaysAwakeUntilTheLastDownloadFinishes() async throws {
        let gate = GatedTransport(data: xip)
        let awake = AwakeLog()
        let library = library(transports: ["99.0": gate], awake: awake)
        library.signedIn(cookie)

        library.download("99.0")
        await gate.waitForFirstCall()
        library.download("99.1")
        await model(library, "99.1").settle()
        #expect(awake.calls == [true], "one download finishing must not let the screen sleep during the other")

        await gate.open()
        await model(library, "99.0").settle()
        #expect(awake.calls == [true, false])
    }

    @Test func theDefaultIsTheNewestInstalledUntilChosenAndOnlyAnInstalledVersionCanBeChosen() async throws {
        let library = library()
        #expect(library.defaultVersion == "99.1", "nothing installed: the newest in the catalog")
        #expect(throws: SDKDefaultsError.notInstalled("99.0")) { try library.makeDefault("99.0") }

        await installBoth(library)
        #expect(library.defaultVersion == "99.1")
        try library.makeDefault("99.0")
        #expect(library.defaultVersion == "99.0")
        #expect(library.defaultEntry?.pin.sdkVersion == "99.0")
    }

    @Test func deletingTheDefaultIsRefusedWhileAnotherVersionCouldTakeOver() async throws {
        let library = library()
        await installBoth(library)
        try library.makeDefault("99.0")

        #expect(throws: SDKDeleteRefusal.isDefault) { try library.delete("99.0") }
        #expect(isInstalled(library, "99.0"))

        try library.delete("99.1")
        await model(library, "99.1").settle()
        #expect(!isInstalled(library, "99.1"))
        #expect(isInstalled(library, "99.0"))
    }

    @Test func theOnlyInstalledVersionCanBeDeletedAndTheDefaultFallsBackToTheNewestInCatalog() async throws {
        let library = library()
        library.signedIn(cookie)
        library.download("99.0"); await model(library, "99.0").settle()
        #expect(library.defaultVersion == "99.0")

        try library.delete("99.0")
        await model(library, "99.0").settle()

        #expect(!library.isInstalled("99.0"))
        #expect(library.defaultVersion == "99.1")
    }

    @Test func deletingWhileABuildIsKnownToRunIsRefusedUpFront() async throws {
        let library = library()
        await installBoth(library)
        try library.makeDefault("99.1")
        library.buildRunningChanged(true)

        #expect(throws: SDKDeleteRefusal.buildInProgress) { try library.delete("99.0") }
        #expect(library.isInstalled("99.0"))

        library.buildRunningChanged(false)
        try library.delete("99.0")
    }

    @Test func deletingWhileTheLockIsHeldSetsIsBuildRunningAndKeepsTheSDK() async throws {
        let building = Flag(false)
        let library = library(toolchain: ToolchainGate(isBusy: { building.value },
                                                       runExclusive: { body in if building.value { return false }; body(); return true }))
        await installBoth(library)
        try library.makeDefault("99.1")
        #expect(!library.isBuildRunning)

        building.value = true
        try library.delete("99.0")  // the library hasn't heard about the build yet
        await model(library, "99.0").settle()

        #expect(library.isInstalled("99.0"))
        #expect(library.isBuildRunning)

        building.value = false
        library.buildRunningChanged(false)
        #expect(!library.isBuildRunning)
    }

    @Test func usedByAsksTheProjectsThatUseTheVersion() {
        let library = library(projectsUsing: { $0 == "99.0" ? ["Notes", "Timer"] : [] })
        #expect(library.usedBy("99.0") == ["Notes", "Timer"])
        #expect(library.usedBy("99.1").isEmpty)
    }

    @Test func offeringSetupStaysQuietWhenAnyVersionIsInstalled() async throws {
        let library = library()
        library.offerSetupIfNeeded()
        #expect(library.isPresentingSetup, "nothing installed")

        let installed = self.library()
        installed.signedIn(cookie)
        installed.download("99.0"); await model(installed, "99.0").settle()
        installed.offerSetupIfNeeded()
        #expect(!installed.isPresentingSetup)
    }

    @Test func aSliceIsInstalledIntoTheVersionItsSettingsDeclare() async throws {
        let library = library()
        let zip = try zipURL("sample-slice")  // SDKSettings.json says 99.0

        library.importChosen(.success(zip))
        await model(library, "99.0").settle()

        #expect(isInstalled(library, "99.0"))
        #expect(!isInstalled(library, "99.1"))
        #expect(library.importProblem == nil)
    }

    @Test func aSliceForAnUnknownVersionFailsAndInstallsNothing() async throws {
        let library = library()
        let url = dir.url.appendingPathComponent("other.zip")
        try ZipWriter.write([.file("SDKSettings.json", data: Data(#"{"Version":"98.5"}"#.utf8), executable: false)], to: url)

        library.importChosen(.success(url))

        #expect(library.importProblem == SDKProblem.importing(.unsupportedVersion("98.5"), version: "98.5"))
        #expect(library.entries.allSatisfy { !$0.model.isInstalled })
        library.dismissImportProblem()
        #expect(library.importProblem == nil)
    }

    @Test func aZipWithoutSettingsIsNotASlice() throws {
        let library = library()
        let url = dir.url.appendingPathComponent("plain.zip")
        try ZipWriter.write([.file("a.txt", data: Data("x".utf8), executable: false)], to: url)
        library.importChosen(.success(url))
        #expect(library.importProblem == SDKProblem.importing(.notASliceZip, version: ""))
    }

    private func zipURL(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: "zip", subdirectory: "Fixtures/SDKIndex"))
    }
}
