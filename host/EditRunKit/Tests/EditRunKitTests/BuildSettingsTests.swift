import Testing
import Foundation
@testable import EditRunKit

/// A `project.json` written before build settings existed.
private let legacyManifest = """
{"id":"ABCDEF01-0000-0000-0000-000000000000","name":"Old","displayName":"Old","bundleID":"studio.test.old",
 "fileOrder":["App.swift","ContentView.swift"],"assetOrder":[],"nameIsAutomatic":false,"allowedDomains":["a.com"],
 "template":"blank","icon":{"symbol":"star.fill","tint":"blue"}}
"""

@Suite struct BuildSettingsTests {
    @Test func manifestWithoutBuildKeyDecodesToDefaults() throws {
        let project = try JSONDecoder().decode(Project.self, from: Data(legacyManifest.utf8))
        #expect(project.build == .default)
        #expect(project.build.swiftMode == .five)
        #expect(project.build.optimization == .debug)
        #expect(project.build.customFlags.isEmpty)
    }

    @Test func aManifestWithoutAnSDKVersionDecodesAsTheOnlySDKThereWas() throws {
        let legacy = try JSONDecoder().decode(Project.self, from: Data(legacyManifest.utf8))
        #expect(legacy.build.sdkVersion == "27.2")
        #expect(BuildSettings.default.sdkVersion == BuildSettings.legacySDKVersion)
        let noBuildKey = try JSONDecoder().decode(BuildSettings.self, from: Data(#"{"swiftMode":6}"#.utf8))
        #expect(noBuildKey.sdkVersion == "27.2")
    }

    @Test func theSDKVersionRoundTripsAndIsNamedInTheSummary() throws {
        let settings = BuildSettings.default.withSDKVersion("27.3")
        let back = try JSONDecoder().decode(BuildSettings.self, from: JSONEncoder().encode(settings))
        #expect(back.sdkVersion == "27.3")
        #expect(settings.summary.contains("iOS 27.3 SDK"))
        #expect(BuildSettings.default.summary.contains("iOS 27.2 SDK"))
    }

    @Test func withSDKVersionLeavesTheOriginalAloneAndTheOtherSettingsIntact() {
        let original = BuildSettings(swiftMode: .six, optimization: .release, customFlags: ["A"])
        let changed = original.withSDKVersion("27.3")
        #expect(original.sdkVersion == "27.2")
        #expect(changed.sdkVersion == "27.3")
        #expect(changed.swiftMode == .six && changed.optimization == .release && changed.customFlags == ["A"])
    }

    @Test func partialBuildObjectFillsInMissingKeys() throws {
        let json = #"{"swiftMode":6,"customFlags":["A"]}"#
        let s = try JSONDecoder().decode(BuildSettings.self, from: Data(json.utf8))
        #expect(s.swiftMode == .six)
        #expect(s.customFlags == ["A"])
        #expect(s.strictConcurrency == .minimal)
        #expect(s.optimization == .debug)
    }

    @Test func projectRoundTripsBuildSettings() throws {
        var project = try JSONDecoder().decode(Project.self, from: Data(legacyManifest.utf8))
        project.build = BuildSettings(swiftMode: .six, strictConcurrency: .targeted, optimization: .release,
                                      customFlags: ["SHOW_X"])
        let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(back == project)
    }

    @Test(arguments: ["DEBUG_MENU", "_X", "a1", "A"])
    func acceptsValidFlagNames(_ name: String) {
        #expect(BuildSettings.isValidFlagName(name))
    }

    @Test(arguments: ["1X", "A-B", "-DX", "A B", "É", "", "A\n", "Ａ"])
    func rejectsInvalidFlagNames(_ name: String) {
        #expect(!BuildSettings.isValidFlagName(name))
    }

    @Test func swiftSixForcesCompleteAndFiveRestoresStoredValue() throws {
        var s = BuildSettings.default
        s = try s.setting(.strictConcurrency, to: "targeted")
        #expect(s.effectiveConcurrency == .targeted)
        s = try s.setting(.swiftVersion, to: "6")
        #expect(s.effectiveConcurrency == .complete)
        #expect(s.strictConcurrency == .targeted)
        s = try s.setting(.swiftVersion, to: "5")
        #expect(s.effectiveConcurrency == .targeted)
    }

    @Test func eachKeyChangesOnlyThatKey() throws {
        let base = BuildSettings.default
        #expect(try base.setting(.swiftVersion, to: "6") == BuildSettings(swiftMode: .six))
        #expect(try base.setting(.strictConcurrency, to: "complete") == BuildSettings(strictConcurrency: .complete))
        #expect(try base.setting(.optimization, to: "release") == BuildSettings(optimization: .release))
        #expect(try base.setting(.customFlags, to: "A, B C") == BuildSettings(customFlags: ["A", "B", "C"]))
    }

    @Test func badValuesThrow() {
        #expect(throws: BuildSettingError.self) { try BuildSettings.default.setting(.swiftVersion, to: "7") }
        #expect(throws: BuildSettingError.self) { try BuildSettings.default.setting(.optimization, to: "fast") }
        #expect(throws: BuildSettingError.self) { try BuildSettings.default.setting(.strictConcurrency, to: "max") }
    }

    @Test func badFlagNameIsNamedInTheError() {
        do {
            _ = try BuildSettings.default.setting(.customFlags, to: "GOOD 1BAD")
            Issue.record("expected a throw")
        } catch {
            #expect(error.localizedDescription.contains("1BAD"))
        }
    }

    @Test func flagsAreDeduplicatedInOrderAndEmptyClears() throws {
        let s = try BuildSettings.default.setting(.customFlags, to: "B,A B,A")
        #expect(s.customFlags == ["B", "A"])
        #expect(try s.setting(.customFlags, to: "").customFlags.isEmpty)
    }

    @Test func flagCountAndLengthAreCapped() throws {
        let tooMany = (0..<33).map { "F\($0)" }.joined(separator: " ")
        #expect(throws: BuildSettingError.self) { try BuildSettings.default.setting(.customFlags, to: tooMany) }
        let max = (0..<32).map { "F\($0)" }.joined(separator: " ")
        #expect(try BuildSettings.default.setting(.customFlags, to: max).customFlags.count == 32)
        let longName = String(repeating: "A", count: 65)
        #expect(throws: BuildSettingError.self) { try BuildSettings.default.setting(.customFlags, to: longName) }
    }

    @Test func keyParsesFromToolNames() {
        #expect(BuildSettings.Key(rawValue: "swift_version") == .swiftVersion)
        #expect(BuildSettings.Key(rawValue: "nope") == nil)
    }
}
