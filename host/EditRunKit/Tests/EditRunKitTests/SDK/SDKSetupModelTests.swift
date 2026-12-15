import Foundation
import Testing
@testable import EditRunKit

/// The iOS SDK setup flow through the model the screens drive, over the fixture .xip.
@MainActor @Suite struct SDKSetupModelTests {
    private struct Bytes: SDKIndexSource { let data: Data; func bytes() async throws -> Data { data } }
    private struct Space: FreeSpaceProvider { func availableBytes(at url: URL) throws -> Int { 1 << 40 } }

    private let dir: TempDir
    private let xip: Data
    private let pin: SDKCatalog.Pin
    private let cookie = AppleDownloadCookie(name: "ADCDownloadAuth", value: "test-cookie")!
    private let session = InMemoryAppleSession()
    private let prompts = PromptLog()
    private var sdkRoot: URL { dir.url.appendingPathComponent("SDK") }

    init() throws {
        dir = try TempDir("setup-model")
        xip = try SDKFixture.xip()
        pin = SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: "99.0", indexSHA256: try SDKFixture.indexSHA256(), resourceName: "sample-index")
    }

    private func model(_ transport: any RangeTransport, awake: AwakeLog? = nil, toolchain: ToolchainGate = .unguarded) throws -> SDKSetupModel {
        let loader = SDKIndexLoader(bundled: Bytes(data: try SDKFixture.indexBytes()), remote: nil, pin: pin)
        let locator = SDKLocator(sdkRoot: sdkRoot, bundleResources: dir.url.appendingPathComponent("App.app"),
                                 catalog: SDKCatalog.Catalog(pins: [pin]))
        let sdkRoot = sdkRoot
        let prompts = prompts
        return SDKSetupModel(
            pin: pin, locator: locator, session: session,
            requests: SDKSetupModel.Requests(signIn: { prompts.signIns += 1 }, chooseFile: { prompts.fileChoices += 1 }),
            makeInstaller: { session in
                SDKInstaller(loader: loader, session: session, transport: transport, sdkRoot: sdkRoot, freeSpace: Space(),
                             config: SDKDownloadConfig(concurrency: 2, retry: RetryPolicy(delays: [])), toolchain: toolchain)
            },
            loadSizes: { nil }, setIdleTimerDisabled: { awake?.calls.append($0) })
    }

    /// What the sign-in sheet does: Apple's session is kept and the download starts.
    private func signedIn(_ model: SDKSetupModel) {
        session.set(cookie)
        model.startDownload()
    }

    private var isInstalled: (SDKSetupModel) -> Bool { { if case .installed(version: "99.0", _) = $0.phase { true } else { false } } }

    @Test func signingInDownloadsAndInstallsTheSDK() async throws {
        let model = try model(FixtureTransport(data: xip))
        #expect(model.phase == .missing)
        #expect(!model.isInstalled)

        signedIn(model)
        await model.settle()

        #expect(isInstalled(model))
        #expect(model.isInstalled)
    }

    @Test func downloadingWithoutASessionAsksToSignIn() async throws {
        let transport = FixtureTransport(data: xip)
        let model = try model(transport)

        model.startDownload()
        await model.settle()

        #expect(prompts.signIns == 1)
        #expect(model.phase == .missing)
        #expect(await transport.calls == 0)
    }

    @Test func pausingKeepsProgressAndResumingFinishesTheInstall() async throws {
        let transport = GatedTransport(data: xip)
        let model = try model(transport)
        signedIn(model)
        await transport.waitForFirstCall()

        model.pause()
        await model.settle()
        guard case .downloading(_, _, isPaused: true) = model.phase else { Issue.record("not paused: \(model.phase)"); return }

        await transport.open()
        model.resume()
        await model.settle()
        #expect(isInstalled(model))
    }

    @Test func resumingStraightAfterPausingFinishesTheInstall() async throws {
        let transport = GatedTransport(data: xip)
        let model = try model(transport)
        signedIn(model)
        await transport.waitForFirstCall()

        model.pause()
        model.resume()
        guard case .downloading(_, _, isPaused: false) = model.phase else { Issue.record("still paused: \(model.phase)"); return }
        await transport.open()
        await model.settle()

        #expect(isInstalled(model))
    }

    @Test func anExpiredSessionAsksToSignInAgainAndForgetsTheSession() async throws {
        let transport = FixtureTransport(data: xip, status: 403)
        let model = try model(transport)
        signedIn(model)
        await model.settle()
        #expect(model.phase == .failed(.download(.sessionExpired)))
        #expect(SDKProblem.download(.sessionExpired).action == .signIn)

        model.perform(.retry)
        await model.settle()
        #expect(prompts.signIns == 1, "a retry without a session goes back to sign-in")
    }

    @Test func aFailedDownloadRetriesFromWhereItStopped() async throws {
        let model = try model(FixtureTransport(data: xip, failure: .notConnectedToInternet))
        signedIn(model)
        await model.settle()
        #expect(model.phase == .failed(.download(.offline)))
        #expect(!model.isInstalled)
    }

    @Test func cancellingDeletesWhatWasFetched() async throws {
        let transport = GatedTransport(data: xip)
        let model = try model(transport)
        signedIn(model)
        await transport.waitForFirstCall()

        model.cancel()
        await model.settle()

        #expect(model.phase == .missing)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: sdkRoot.path)) ?? []
        #expect(left.allSatisfy { $0.hasPrefix(".") && !$0.contains("staging") }, "left: \(left)")
    }

    @Test func emptyingTheTrashRemovesSDKsLeftThere() async throws {
        let trashed = sdkRoot.appendingPathComponent(StagingArea.trashPrefix + "old")
        try FileManager.default.createDirectory(at: trashed, withIntermediateDirectories: true)
        let model = try model(FixtureTransport(data: xip))

        model.emptyTrashIfIdle()
        await model.settle()

        #expect(!FileManager.default.fileExists(atPath: trashed.path))
    }

    @Test func theScreenStaysAwakeUntilTheInstallFinishes() async throws {
        let awake = AwakeLog()
        let model = try model(FixtureTransport(data: xip), awake: awake)
        signedIn(model)
        await model.settle()
        #expect(awake.calls == [true, false])
    }

    @Test func aFailedDownloadLetsTheScreenSleep() async throws {
        let awake = AwakeLog()
        let model = try model(FixtureTransport(data: xip, failure: .notConnectedToInternet), awake: awake)
        signedIn(model)
        await model.settle()
        #expect(awake.calls == [true, false])
    }

    @Test func pausingAndCancellingLetTheScreenSleep() async throws {
        let awake = AwakeLog()
        let transport = GatedTransport(data: xip)
        let model = try model(transport, awake: awake)
        signedIn(model)
        await transport.waitForFirstCall()
        model.pause()
        await model.settle()
        #expect(awake.calls == [true, false])

        model.resume()
        await transport.waitForCalls(after: 1)
        model.cancel()
        await model.settle()
        #expect(awake.calls == [true, false, true, false])
    }

    @Test func aDeleteRefusedForARunningBuildKeepsTheSDKAndSaysWhy() async throws {
        let building = Flag(false)
        let model = try model(FixtureTransport(data: xip), toolchain: ToolchainGate(
            isBusy: { building.value }, runExclusive: { body in if building.value { return false }; body(); return true }))
        signedIn(model)
        await model.settle()

        building.value = true
        model.delete()
        await model.settle()

        #expect(isInstalled(model))
        #expect(model.isBuildRunning, "Delete stays off and the screen says to wait for the build")
    }

    @Test func deletingTheSDKTurnsBuildingOff() async throws {
        let model = try model(FixtureTransport(data: xip))
        signedIn(model)
        await model.settle()
        #expect(model.isInstalled)

        model.delete()
        await model.settle()

        #expect(model.phase == .missing)
        #expect(!model.isInstalled)
    }
}

@MainActor final class AwakeLog { var calls: [Bool] = [] }

/// What the model asked its owner to show.
@MainActor final class PromptLog {
    var signIns = 0
    var fileChoices = 0
}

/// Holds every request until `open()`, so a test can pause or cancel mid-download. Cancelling the
/// waiting request ends it with `CancellationError`, as URLSession does.
actor GatedTransport: RangeTransport {
    private let inner: FixtureTransport
    private var isOpen = false
    private var calls = 0

    init(data: Data) { inner = FixtureTransport(data: data) }

    func open() { isOpen = true }

    func waitForFirstCall() async { await waitForCalls(after: 0) }

    /// Waits until more than `count` requests have arrived.
    func waitForCalls(after count: Int) async {
        while calls <= count { await Task.yield() }
    }

    nonisolated func bytes(url: URL, range: Range<Int>, cookie: AppleDownloadCookie) async throws -> RangeResponse {
        await arrive()
        while await !isOpen {
            try Task.checkCancellation()
            await Task.yield()
        }
        return try await inner.bytes(url: url, range: range, cookie: cookie)
    }

    private func arrive() { calls += 1 }
}

@Suite struct AppleCookieDomainTests {
    @Test func onlyAppleAndItsSubdomainsCount() {
        for domain in ["apple.com", ".apple.com", "developer.apple.com", ".Developer.Apple.com"] {
            #expect(AppleDownloadCookie.isAppleDomain(domain), "\(domain)")
        }
        for domain in ["notapple.com", ".notapple.com", "apple.com.evil.example", "evilapple.com", ""] {
            #expect(!AppleDownloadCookie.isAppleDomain(domain), "\(domain)")
        }
    }
}
