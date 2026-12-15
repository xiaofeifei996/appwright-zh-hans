import Foundation
import Testing
@testable import EditRunKit

@Suite struct MissingSDKPromptTests {
    private static func pin(_ version: String) -> SDKCatalog.Pin {
        SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: version, indexSHA256: String(repeating: "a", count: 64), resourceName: "iphoneos-\(version)")
    }
    private let catalog = SDKCatalog.Catalog(pins: [pin("27.3"), pin("27.2")])

    private func resolve(project: String, installed: [String], default defaultVersion: String) -> MissingSDKPrompt? {
        MissingSDKPrompt.resolve(projectVersion: project, installed: installed, catalog: catalog, defaultVersion: defaultVersion)
    }

    @Test func anInstalledSDKNeedsNoPrompt() {
        #expect(resolve(project: "27.2", installed: ["27.2"], default: "27.2") == nil)
        #expect(resolve(project: "27.2", installed: ["27.3", "27.2"], default: "27.3") == nil)
    }

    @Test func aCatalogedMissingSDKOffersDownloadAndTheDefault() throws {
        let prompt = try #require(resolve(project: "27.2", installed: ["27.3"], default: "27.3"))
        #expect(prompt.title == "This project uses the iOS 27.2 SDK")
        #expect(prompt.actions == [.download("27.2"), .useDefault("27.3")])
        #expect(prompt.message == nil)
    }

    @Test func anUncatalogedSDKOffersOnlyTheDefaultAndSaysWhy() throws {
        let prompt = try #require(resolve(project: "28.0", installed: ["27.3"], default: "27.3"))
        #expect(prompt.title == "This project uses the iOS 28.0 SDK")
        #expect(prompt.actions == [.useDefault("27.3")])
        #expect(prompt.message == "This version of Appwright can't download that SDK.")
    }

    @Test func whenTheDefaultIsTheMissingVersionOnlyDownloadIsOffered() throws {
        let prompt = try #require(resolve(project: "27.3", installed: [], default: "27.3"))
        #expect(prompt.actions == [.download("27.3")])
    }

    @Test func theDefaultIsOnlyOfferedWhenItIsInstalled() throws {
        let prompt = try #require(resolve(project: "27.2", installed: [], default: "27.3"))
        #expect(prompt.actions == [.download("27.2")], "using an uninstalled default would just prompt again")
    }

    @Test func anUncatalogedSDKWithNothingInstalledOffersToDownloadTheDefaultAndUseIt() throws {
        let prompt = try #require(resolve(project: "28.0", installed: [], default: "27.3"))
        #expect(prompt.actions == [.downloadAndUse("27.3")])
        #expect(prompt.message == "This version of Appwright can't download that SDK.")
    }

    @Test func noActionCanSucceedWithoutBeingOffered() throws {
        for installed in [[], ["27.2"]] {
            for project in ["27.3", "27.2", "28.0"] where !installed.contains(project) {
                let defaultVersion = installed.first ?? "27.3"
                let prompt = try #require(resolve(project: project, installed: installed, default: defaultVersion))
                #expect(!prompt.actions.isEmpty)
                for action in prompt.actions {
                    switch action {
                    case let .download(version), let .downloadAndUse(version):
                        #expect(catalog.pin(sdkName: "iphoneos", version: version) != nil)
                    case let .useDefault(version):
                        #expect(version != project && installed.contains(version))
                    }
                }
            }
        }
    }

    @Test func downloadAndUseWritesTheDefaultIntoTheSettings() {
        #expect(MissingSDKPrompt.apply(.downloadAndUse("27.3"), to: BuildSettings(sdkVersion: "28.0")).sdkVersion == "27.3")
    }

    @Test func usingTheDefaultWritesItIntoTheSettingsAndTouchesNothingElse() {
        let settings = BuildSettings(swiftMode: .six, optimization: .release, customFlags: ["A"], sdkVersion: "27.2")
        let applied = MissingSDKPrompt.apply(.useDefault("27.3"), to: settings)
        #expect(applied.sdkVersion == "27.3")
        #expect(applied.swiftMode == .six && applied.optimization == .release && applied.customFlags == ["A"])
        #expect(settings.sdkVersion == "27.2")
    }

    @Test func downloadingLeavesTheSettingsAlone() {
        let settings = BuildSettings(sdkVersion: "27.2")
        #expect(MissingSDKPrompt.apply(.download("27.2"), to: settings) == settings)
    }
}

@Suite struct ModuleCachePathTests {
    private let caches = URL(fileURLWithPath: "/var/caches", isDirectory: true)

    @Test func thePathNamesTheTargetAndTheSDKVersion() {
        #expect(ModuleCachePath.url(caches: caches, target: "device", sdkVersion: "27.2").lastPathComponent == "ModuleCache-device-27.2")
    }

    @Test func twoVersionsNeverShareACache() {
        #expect(ModuleCachePath.url(caches: caches, target: "device", sdkVersion: "27.2")
                != ModuleCachePath.url(caches: caches, target: "device", sdkVersion: "27.3"))
    }

    @Test func aHostileVersionStaysInsideTheCachesFolder() {
        for version in ["../../x", "27.2/../..", "a/b", ""] {
            let url = ModuleCachePath.url(caches: caches, target: "device", sdkVersion: version)
            #expect(url.deletingLastPathComponent().path == caches.path, "\(version)")
        }
    }
}
