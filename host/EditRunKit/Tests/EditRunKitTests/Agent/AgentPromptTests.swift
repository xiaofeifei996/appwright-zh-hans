import Testing
@testable import EditRunKit

@Suite struct AgentPromptTests {
    @Test func aNewThreadsPrefixTellsTheAgentToKeepNotes() {
        let prefix = AgentPrefix.current
        #expect(prefix.tools.contains { $0.name == "update_notes" })
        #expect(prefix.system.contains("Keep project notes: the app's purpose, key decisions, data model, and anything the user asked you to remember."))
        #expect(prefix.system.contains("Never put secrets in them."))
    }

    @Test func aNewThreadsPrefixOffersGrepFilesAndSaysWhenToUseIt() {
        let prefix = AgentPrefix.current
        #expect(prefix.tools.contains { $0.name == "grep_files" })
        #expect(prefix.system.contains("Use grep_files to find symbols before editing large projects instead of reading every file."))
    }

    @Test func theSystemPromptTellsTheModelWhenAndHowToAsk() {
        let prompt = AgentPrompt.system
        #expect(prompt.contains("ask_user"))
        #expect(prompt.contains("before writing any files"))
        #expect(prompt.contains("only tool call"))
        #expect(prompt.contains("you decide"))
    }

    @Test func theSystemPromptAsksForOneIconForANewAppAndListsTheTints() {
        let prompt = AgentPrompt.system
        #expect(prompt.contains("When creating a new app, call set_app_icon once"))
        // Never in the same turn as ask_user, which must be called alone.
        #expect(prompt.contains("after any questions, together with your first file writes"))
        #expect(prompt.contains("after any questions and before your first file writes, read overview with design_guide"))
        for tint in AppTint.allCases { #expect(prompt.contains(tint.rawValue), "\(tint.rawValue) missing") }
    }

    @Test func theSystemPromptListsEveryFrameworkAvailableToGuestApps() {
        for framework in GuestFrameworks.available { #expect(AgentPrompt.system.contains(framework), "\(framework) missing") }
    }

    @Test func theAgentIsOfferedTheFrameworksTheSliceCarries() {
        for framework in ["SwiftData", "CoreMotion", "Charts", "Contacts", "EventKit", "WebKit", "SpriteKit", "SceneKit",
                          "NaturalLanguage", "CoreHaptics"] {
            #expect(GuestFrameworks.available.contains(framework), "\(framework) not offered")
        }
    }

    @Test func theSystemPromptOffersLocalNotificationsAndHowTheyBehave() {
        let prompt = AgentPrompt.system
        #expect(prompt.contains("UserNotifications (local only)"))
        #expect(prompt.contains("Local notifications work: request authorization, then schedule with time-interval or calendar triggers. "
                                + "No custom sounds, attachments, actions or location triggers. Inside Appwright, tapping a notification reopens the app."))
        #expect(prompt.contains("In an exported app, set a UNUserNotificationCenterDelegate if the app must handle taps itself."))
    }

    @Test func pushNotificationsStayUnavailable() {
        #expect(GuestFrameworks.unavailable.contains("push notifications"))
        #expect(AgentPrompt.system.contains("Not available, so don't try them: push notifications"))
    }

    @Test func theSystemPromptSaysCoreMLHasNoBundledModels() {
        #expect(AgentPrompt.system.contains("CoreML (no bundled models)"))
    }

    @Test func theSystemPromptWarnsThatPrivacyGatedCapabilitiesMayBeUnavailable() {
        #expect(AgentPrompt.system.contains(GuestFrameworks.capabilityNote))
        #expect(GuestFrameworks.capabilityNote.contains("handle denial gracefully"))
    }

    @Test func everyFrameworkThatPromptsForPermissionIsOfferedAndNamedInTheNote() {
        #expect(!GuestFrameworks.permissionPrompts.isEmpty)
        for (framework, what) in GuestFrameworks.permissionPrompts {
            #expect(GuestFrameworks.available.contains(framework), "\(framework) prompts but is not offered")
            #expect(GuestFrameworks.capabilityNote.contains("\(framework) (\(what))"), "\(framework) missing from the note")
        }
        #expect(GuestFrameworks.permissionPrompts["PhotosUI"] == nil)
        #expect(GuestFrameworks.capabilityNote.contains("PhotosPicker (PhotosUI) needs no permission"))
        #expect(!GuestFrameworks.capabilityNote.contains("photo library"))
        for framework in ["AVFoundation", "CoreLocation", "Speech", "CoreMotion", "Contacts", "EventKit"] {
            #expect(GuestFrameworks.permissionPrompts[framework] != nil, "\(framework) should be marked as prompting")
        }
    }

    @Test func entitlementGatedFrameworksAreNotOfferedAndTheHardLimitsAreStated() {
        let limits = GuestFrameworks.unavailable
        for framework in ["HealthKit", "HomeKit", "CloudKit"] { #expect(!GuestFrameworks.available.contains(framework)) }
        for name in ["push notifications", "iCloud", "HealthKit", "HomeKit", "Siri", "Apple Pay", "NFC", "App Groups", "widgets", "CoreBluetooth", "LocalAuthentication", "Photos"] {
            #expect(limits.contains(name), "\(name) missing from the limits")
        }
        #expect(AgentPrompt.system.contains("Not available"))
        #expect(AgentPrompt.system.contains(limits))
    }

    @Test func everyOfferedToolIsNamedInThePrompt() {
        for spec in AgentTools.specs { #expect(AgentPrompt.system.contains(spec.name), "\(spec.name) missing") }
    }

    @Test func theAssetsSectionExplainsLoadingFromTheBundleAndWhenToDownload() {
        let prompt = AgentPrompt.system
        #expect(prompt.contains("Assets:"))
        for needle in ["Bundle.main.url(forResource:withExtension:)", "UIImage(named:)", "JSONDecoder", "AVPlayer",
                       "CTFontManagerRegisterFontsForURL", "MLModel.compileModel(at:)"] {
            #expect(prompt.contains(needle), "\(needle) missing")
        }
        #expect(prompt.contains("Prefer drawing simple graphics in SwiftUI"))
        #expect(prompt.contains("well-known public-domain or permissively licensed sources"))
        #expect(prompt.contains("Mention each download in your summary"))
        #expect(prompt.contains("1 MB per write_asset call, 10 MB per file, 50 MB per project, 10 downloads per request"))
    }

    @Test func theAssetsSectionExplainsAttachmentsAreReferences() {
        let prompt = AgentPrompt.system
        #expect(prompt.contains("Attachments:"))
        #expect(prompt.contains("references"))
        #expect(prompt.contains("only when the app needs that file at run time"))
        #expect(prompt.contains("add_to_app"))
        #expect(prompt.contains("view_attachment"))
        #expect(prompt.contains("match it"))
    }

    @Test func theTargetNoLongerForbidsResources() {
        #expect(!AgentPrompt.system.contains("no resources"))
        #expect(!AgentPrompt.system.contains("no asset catalogs"))
    }

    @Test func assetsSectionDescribesPaths() {
        let prompt = AgentPrompt.system
        #expect(prompt.contains("Bundle.main"))
        #expect(prompt.contains("not an .xcassets catalog"))
        #expect(prompt.contains("paths, up to 4 levels"))
        #expect(prompt.contains("files keep their folders in the bundle"))
        #expect(prompt.contains(#"Bundle.main.url(forResource: "click", withExtension: "caf", subdirectory: "Sounds")"#))
        #expect(!prompt.contains("flat names"))
        // Swift files stay in a flat list.
        #expect(prompt.contains("made only of .swift files in a flat list (no folders)"))
    }

    @Test func assetExtensionListNamesEveryAllowedKind() {
        let line = AgentPrompt.system.split(separator: "\n").first { $0.contains("Assets are the project's non-Swift files") }.map(String.init) ?? ""
        for ext in AssetKind.extensions.keys {
            #expect(line.contains(ext), "\(ext) is an allowed asset extension, so the Assets line has to list it")
        }
    }

    @Test func localizationGuidance() {
        let prompt = AgentPrompt.system
        #expect(prompt.contains("Localizable.xcstrings"))
        #expect(prompt.contains("String(localized:)"))
        #expect(prompt.contains(#"Text("key")"#))
        #expect(prompt.contains("stringUnit"))
        #expect(prompt.contains("plural"))
        for category in ["zero", "one", "two", "few", "many", "other"] { #expect(prompt.contains(category)) }
        #expect(prompt.contains("substitutions"))
        #expect(prompt.contains("device variations"), "the unsupported part of the format is stated")
        #expect(prompt.contains(".lproj"), "hand-written lproj files are accepted")
        #expect(prompt.contains("sourceLanguage"))
        #expect(prompt.contains("Localization:"), "its own section, so the agent finds it")
        #expect(prompt.contains(#"table: "Menu""#) && !prompt.contains("Menus/Menu.xcstrings"), "the second-table example is at the root")
        #expect(prompt.contains("Bundle(url:)"), "a catalog in a folder needs its own bundle lookup")
    }

    @Test func theTargetStatesTheInjectedDeploymentTargetAndAsksForAvailabilityChecks() {
        let prompt = AgentPrompt.system(webSearch: false, build: .init(minOS: "31.4"))
        #expect(prompt.contains("deployment target is iOS 31.4, the newest iOS both this iPhone and the SDK support"))
        #expect(prompt.contains("if #available"))
        #expect(prompt.contains("availability on iOS 31.4"))
        #expect(!prompt.contains("SwiftUI, iOS 17,"))
    }

    @Test func noPromptHardCodesAMinimumVersion() {
        #expect(!AgentPrompt.system.contains("17.0"))
        #expect(AgentPrompt.system.contains("deployment target is the iOS version of this iPhone"))
    }

    @Test func theTargetStatesEachNonDefaultBuildSetting() {
        let settings = BuildSettings(swiftMode: .six, strictConcurrency: .targeted, optimization: .release, customFlags: ["SHOW_X", "B"])
        let prompt = AgentPrompt.system(webSearch: false, build: .init(minOS: "27.2", settings: settings))
        #expect(prompt.contains("Swift 6 language mode"))
        #expect(prompt.contains("complete strict concurrency"))
        #expect(prompt.contains("release optimization (-O)"))
        #expect(prompt.contains("custom flags SHOW_X, B"))
    }

    @Test func theTargetNamesTheProjectsSDK() {
        let prompt = AgentPrompt.system(webSearch: false, build: .init(minOS: "27.2", settings: BuildSettings.default.withSDKVersion("27.3")))
        #expect(prompt.contains("iOS 27.3 SDK"))
        #expect(AgentPrompt.system(webSearch: false, build: .init(minOS: "27.2")).contains("iOS 27.2 SDK"))
    }

    @Test func defaultSettingsStillRenderAndTheAgentIsToldToUseTheTool() {
        let prompt = AgentPrompt.system(webSearch: false, build: .init(minOS: "27.2"))
        #expect(prompt.contains("Swift 5 language mode, minimal strict concurrency, debug optimization (-Onone), no custom flags, iOS 27.2 SDK"))
        #expect(prompt.contains("set_build_setting"))
        #expect(prompt.contains("tell the user what you changed"))
    }

    @Test func theToolsSectionNamesTheAssetTools() {
        #expect(AgentPrompt.system.contains("- write_asset"))
        #expect(AgentPrompt.system.contains("- download_asset"))
    }

    @Test func theSystemPromptExplainsWhenToRunAndHowToReadACrash() {
        let prompt = AgentPrompt.system
        #expect(prompt.contains("- run launches the app"))
        #expect(prompt.contains("especially to app launch, state or persistence"))
        #expect(prompt.contains("Read crash reports and logs"))
        #expect(prompt.contains("print is visible to you through run"))
    }

    @Test func theSystemPromptTellsTheModelHowAndWhenToTakeAScreenshot() {
        let prompt = AgentPrompt.system
        #expect(prompt.contains("run with screenshot: true"))
        #expect(prompt.contains("layout, text cut off, contrast, dark mode and empty states"))
        #expect(prompt.contains("Don't take a screenshot on every run"))
        #expect(prompt.contains("If the screenshot is blank or missing, say so; don't guess"))
    }

    @Test func theSystemPromptTellsTheModelToTapThroughTheMainFlowWithSteps() {
        let prompt = AgentPrompt.system
        #expect(!prompt.contains("you can't tap or scroll"))
        #expect(prompt.contains("After building UI, check the main flow: tap through it with steps"))
        #expect(prompt.contains("Use labels from the latest element list"))
        #expect(prompt.contains("Give important controls accessibility labels, which helps VoiceOver too"))
        #expect(prompt.contains("You can't drag, pinch, long-press, use system permission alerts, share sheets or photo pickers, or press the keyboard's own keys"))
        #expect(prompt.contains("If a step comes back stale, read the latest list again rather than guessing"))
        // In-process steps can't press alert buttons: the agent must not blame the app or loop on it.
        #expect(prompt.contains("Alert buttons may not respond to steps. That is a limit of the checker, not a bug in the app. Don't retry or report it as a bug; put steps that need the alert gone in a new run (each run relaunches the app)."))
        #expect(!prompt.contains("tell the user rather than retrying"))
    }

    @Test func theDesignSectionNamesBothToolsAndEveryTopicWithItsOneLiner() {
        let prompt = AgentPrompt.system
        #expect(prompt.contains("- design_guide"))
        #expect(prompt.contains("- apple_docs"))
        for topic in DesignGuideCatalog.topics { #expect(prompt.contains("- \(topic.slug): \(topic.oneLine)"), "\(topic.slug) missing") }
    }

    @Test func theDesignSectionTellsTheModelWhenToReadAndWhenToLookUp() {
        let prompt = AgentPrompt.system
        #expect(prompt.contains("after any questions and before your first file writes, read overview"))
        #expect(prompt.contains("only when you are unsure"))
        #expect(prompt.contains("Prefer system components and semantic styles"))
    }


    @Test func theSystemPromptAllowsApprovedNetworkAccessInPlaceOfTheOldBan() {
        let prompt = AgentPrompt.system
        #expect(!prompt.contains("Don't use the network"))
        #expect(prompt.contains("No third-party libraries"))
        for needle in ["URLSession", "WebSocket", "request_network_access", "Request each domain before writing code that calls it",
                       "Prefer HTTPS", "offline", "Never hard-code secrets", "Keychain"] {
            #expect(prompt.contains(needle), "\(needle) missing")
        }
    }

    @Test func thePromptAllowsPackagesWithTheSpecsThreeRules() {
        let prompt = AgentPrompt.system
        #expect(!prompt.contains("No Swift packages"))
        for needle in ["add_package", "remove_package", "Prefer Apple frameworks",
                       "Only pure-Swift GitHub packages work", "Name the packages you added and their licenses in your summary",
                       "\(AgentTools.maxPackageAdds) add_package calls per request", "import line"] {
            #expect(prompt.contains(needle), "\(needle) missing")
        }
    }
}
