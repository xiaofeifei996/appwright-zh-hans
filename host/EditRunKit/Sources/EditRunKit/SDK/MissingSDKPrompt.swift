import Foundation

/// What to ask when a project's SDK isn't installed: download it, or move the project to the default SDK.
/// Only actions that can succeed are offered.
public struct MissingSDKPrompt: Equatable, Sendable {
    public enum Action: Hashable, Sendable {
        case download(String)
        case useDefault(String)
        /// The project's version can't be downloaded and nothing is installed: get the default, then use it.
        case downloadAndUse(String)
    }

    public let title: String
    /// Extra explanation, when the plain two-action prompt would mislead.
    public let message: String?
    public let actions: [Action]

    /// Nil when the project's SDK is installed.
    public static func resolve(projectVersion: String, installed: [String], catalog: SDKCatalog.Catalog,
                               defaultVersion: String, sdkName: String = "iphoneos") -> MissingSDKPrompt? {
        guard !installed.contains(projectVersion) else { return nil }
        let isCataloged = catalog.pin(sdkName: sdkName, version: projectVersion) != nil
        var actions: [Action] = []
        if isCataloged { actions.append(.download(projectVersion)) }
        if defaultVersion != projectVersion {
            if installed.contains(defaultVersion) { actions.append(.useDefault(defaultVersion)) }
            else if !isCataloged, catalog.pin(sdkName: sdkName, version: defaultVersion) != nil { actions.append(.downloadAndUse(defaultVersion)) }
        }
        return MissingSDKPrompt(title: "This project uses the iOS \(projectVersion) SDK",
                                message: isCataloged ? nil : "This version of Appwright can't download that SDK.",
                                actions: actions)
    }

    /// The settings after `action`: `useDefault` writes that version in; `download` changes nothing.
    public static func apply(_ action: Action, to settings: BuildSettings) -> BuildSettings {
        switch action {
        case .download: settings
        case let .useDefault(version), let .downloadAndUse(version): settings.withSDKVersion(version)
        }
    }
}
