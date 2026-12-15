import Testing
import Foundation
@testable import EditRunKit

@Suite struct ExportPlistTests {
    private let original: [String: Any] = [
        "CFBundleIdentifier": "com.example.guest.abc",
        "CFBundleExecutable": "Timer",
        "CFBundleDisplayName": "old",
        "CFBundleShortVersionString": "0.9",
        "CFBundleVersion": "41",
        "MinimumOSVersion": testMinOS,
        "UIDeviceFamily": [1, 2],
    ]

    private func patched(usage: [String: String] = ["NSCameraUsageDescription": "Camera please"]) -> [String: Any] {
        ExportPlist.patched(original, displayName: "Timer App", bundleVersion: "42.3", usageDescriptions: usage)
    }

    @Test func setsDisplayNameAndVersions() {
        let plist = patched()
        #expect(plist["CFBundleDisplayName"] as? String == "Timer App")
        #expect(plist["CFBundleShortVersionString"] as? String == "1.0")
        #expect(plist["CFBundleVersion"] as? String == "42.3")
    }

    @Test func keepsTheBundleIDAndEveryOtherKey() {
        let plist = patched()
        #expect(plist["CFBundleIdentifier"] as? String == "com.example.guest.abc")
        #expect(plist["CFBundleExecutable"] as? String == "Timer")
        #expect(plist["MinimumOSVersion"] as? String == testMinOS)
        #expect(plist["UIDeviceFamily"] as? [Int] == [1, 2])
    }

    @Test func iconKeysNameEveryFileOnPhoneAndPad() throws {
        let plist = patched()
        let phone = try #require(plist["CFBundleIcons"] as? [String: Any])
        let phonePrimary = try #require(phone["CFBundlePrimaryIcon"] as? [String: Any])
        #expect(phonePrimary["CFBundleIconFiles"] as? [String] == ["AppIcon60x60"])
        let pad = try #require(plist["CFBundleIcons~ipad"] as? [String: Any])
        let padPrimary = try #require(pad["CFBundlePrimaryIcon"] as? [String: Any])
        #expect(padPrimary["CFBundleIconFiles"] as? [String] == ["AppIcon60x60", "AppIcon76x76", "AppIcon83.5x83.5"])
    }

    @Test func everyDeclaredIconFileHasAPixelSize() {
        let sizes = Dictionary(uniqueKeysWithValues: ExportIcon.files.map { ($0.name, $0.pixels) })
        #expect(sizes == [
            "AppIcon60x60@2x.png": 120, "AppIcon60x60@3x.png": 180,
            "AppIcon76x76@2x.png": 152, "AppIcon83.5x83.5@2x.png": 167,
        ])
    }

    @Test func mergesUsageStrings() {
        let plist = patched(usage: ["NSCameraUsageDescription": "Camera please", "NSContactsUsageDescription": "Contacts"])
        #expect(plist["NSCameraUsageDescription"] as? String == "Camera please")
        #expect(plist["NSContactsUsageDescription"] as? String == "Contacts")
    }

    @Test func doesNotMutateItsInput() {
        _ = patched()
        #expect(original["CFBundleVersion"] as? String == "41")
        #expect(original["CFBundleIcons"] == nil)
    }

    @Test func usageDescriptionsKeepOnlyNonEmptyUsageStrings() {
        let info: [String: Any] = [
            "NSCameraUsageDescription": "Camera",
            "NSContactsUsageDescription": "",
            "NSLocationWhenInUseUsageDescription": 7,
            "NSAppTransportSecurity": ["NSAllowsLocalNetworking": true],
            "CFBundleName": "Appwright",
            "NSFakeUsageDescriptionX": "no",
        ]
        #expect(ExportPlist.usageDescriptions(from: info) == ["NSCameraUsageDescription": "Camera"])
    }
}

/// The strings come from the running host's Info.plist, so nothing is copied into Swift. This guards the source: a
/// key dropped from `host/Info.plist` or `host/project.yml` fails here, not as a crash in an exported app.
@Suite struct HostUsageStringsTests {
    static let expectedKeys: Set<String> = [
        "NSBluetoothAlwaysUsageDescription", "NSCalendarsFullAccessUsageDescription",
        "NSCalendarsWriteOnlyAccessUsageDescription", "NSCameraUsageDescription", "NSContactsUsageDescription",
        "NSFaceIDUsageDescription", "NSLocalNetworkUsageDescription", "NSLocationWhenInUseUsageDescription",
        "NSMicrophoneUsageDescription", "NSMotionUsageDescription", "NSPhotoLibraryAddUsageDescription",
        "NSPhotoLibraryUsageDescription", "NSRemindersFullAccessUsageDescription", "NSSpeechRecognitionUsageDescription",
    ]

    private var hostDir: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    @Test func hostInfoPlistCarriesEveryPinnedUsageKey() throws {
        let data = try Data(contentsOf: hostDir.appendingPathComponent("Info.plist"))
        let info = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(Set(ExportPlist.usageDescriptions(from: info).keys) == Self.expectedKeys)
    }

    @Test func projectYmlDeclaresEveryPinnedUsageKey() throws {
        let yml = try String(contentsOf: hostDir.appendingPathComponent("project.yml"), encoding: .utf8)
        let declared = Set(yml.split(separator: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let colon = trimmed.firstIndex(of: ":") else { return nil }
            let key = String(trimmed[..<colon])
            return key.hasPrefix("NS") && key.hasSuffix("UsageDescription") ? key : nil
        })
        #expect(Self.expectedKeys.isSubset(of: declared), "missing: \(Self.expectedKeys.subtracting(declared))")
    }
}

@Suite struct ExportPlistLocalizationTests {
    /// An exported app keeps the region and languages the build wrote: dropping them makes iOS ignore the lprojs.
    @Test func keepsLocalizationKeys() {
        let plist = ExportPlist.patched(["CFBundleIdentifier": "a.b", "CFBundleDevelopmentRegion": "fr",
                                         "CFBundleLocalizations": ["en", "fr"]],
                                        displayName: "App", bundleVersion: "1", usageDescriptions: [:])
        #expect(plist["CFBundleDevelopmentRegion"] as? String == "fr")
        #expect(plist["CFBundleLocalizations"] as? [String] == ["en", "fr"])
    }
}
