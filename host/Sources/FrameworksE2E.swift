#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-frameworks-e2e`): one-file guest apps that use AVFoundation, AVKit, Vision, CoreML, MapKit,
/// PhotosUI, Speech, CoreLocation, Charts, Contacts, EventKit, WebKit, SpriteKit, SceneKit, NaturalLanguage, CoreHaptics and UserNotifications visibly at launch are built through the real `BuildService` (so lld resolves
/// their autolink entries against the SDK slice), launched in the stub runtime and watched. Then the bundled framework
/// probe guest is built and launched without pressing Start. A case passes when the build succeeds and the launch
/// is healthy at the end of the watch window. Nothing touches the network, a key or a permission prompt.
///
/// Timings: the module cache is emptied first, so the first build is the cold one (AVFoundation's first import); it
/// is then rebuilt for the warm number.
///
/// Writes `Documents/frameworks-e2e/frameworks-e2e.json` and finally `DONE`.
@MainActor
final class FrameworksE2EScenario: ScriptedScenario {
    static let flag = "-frameworks-e2e"
    static let watchWindow: Duration = .seconds(4)

    struct Case: Codable {
        var name: String
        var phase: String
        var buildStatus: String
        var errors: [String]
        var buildMs: Int
        var launchOutcome: String
        var watchEnd: String
        var healthy: Bool
    }

    struct Result: Codable {
        var pass: Bool
        var runtime: String
        var cases: [Case]
        var coldBuildMs: Int?
        var warmBuildMs: Int?
    }

    let openProjectID: UUID? = nil
    private let model: ProjectBuildModel
    private let store: ProjectStore
    private let output: URL
    private let runsRoot: URL
    private let probe: LaunchProbe

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> FrameworksE2EScenario? {
        guard args.contains(flag) else { return nil }
        return FrameworksE2EScenario(store: store, documents: documents, model: model)
    }

    private init(store: ProjectStore, documents: URL, model: ProjectBuildModel) {
        self.model = model
        self.store = store
        probe = LaunchProbe(launcher: model.launcher, presents: false)
        output = documents.appendingPathComponent("frameworks-e2e")
        runsRoot = documents.appendingPathComponent("runs")
        try? FileManager.default.removeItem(at: output)
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for stale in store.list().projects where stale.name.hasPrefix("FW E2E") { try? store.delete(stale.id) }
        Task { await self.run() }
    }

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    private func run() async {
        let moduleCache = BuildPaths.live().moduleCache(for: BuildPaths.target)
        try? FileManager.default.removeItem(at: moduleCache)
        var cases: [Case] = []
        var cold: Int?
        var warm: Int?
        for app in Self.apps {
            let first = await exercise(name: app.name, source: app.source, phase: app.name == "AVFoundation" ? "cold" : "warm-cache")
            if app.name == "AVFoundation" {
                cold = first.buildMs
                cases.append(first)
                let again = await exercise(name: "AVFoundation", source: app.source, phase: "warm")
                warm = again.buildMs
                cases.append(again)
            } else {
                cases.append(first)
            }
        }
        // Cross-import pairs that already worked before the overlays were enabled (SwiftData+CoreData, CoreMotion+SwiftUI).
        if let url = Bundle.main.url(forResource: "crossimports", withExtension: "swift", subdirectory: "Samples"),
           let source = try? String(contentsOf: url, encoding: .utf8) {
            cases.append(await exercise(name: "CrossImports", source: source, phase: "SwiftData+CoreData, CoreMotion+SwiftUI"))
        } else {
            cases.append(Case(name: "CrossImports", phase: "crossimports", buildStatus: "missing",
                              errors: ["Samples/crossimports.swift not bundled"], buildMs: 0, launchOutcome: "-", watchEnd: "-", healthy: false))
        }
        if let url = Bundle.main.url(forResource: "fwprobe", withExtension: "swift", subdirectory: "Samples"),
           let source = try? String(contentsOf: url, encoding: .utf8) {
            cases.append(await exercise(name: "FrameworkProbe", source: source, phase: "probe, Start not pressed"))
            // The probe's build must not stay launchable: an agent request that ends without building calls this.
            let launchesBefore = probe.records.count
            await model.launchLastBuild()
            cases.append(Case(name: "ProbeNotRelaunched", phase: "launchLastBuild after the probe", buildStatus: "-", errors: [],
                              buildMs: 0, launchOutcome: "-", watchEnd: "-", healthy: probe.records.count == launchesBefore))
        } else {
            cases.append(Case(name: "FrameworkProbe", phase: "probe", buildStatus: "missing", errors: ["Samples/fwprobe.swift not bundled"],
                              buildMs: 0, launchOutcome: "-", watchEnd: "-", healthy: false))
        }
        let result = Result(pass: cases.allSatisfy(\.healthy), runtime: probe.runtimeName ?? "unknown", cases: cases,
                            coldBuildMs: cold, warmBuildMs: warm)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("frameworks-e2e.json")) }
        try? model.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }

    private func exercise(name: String, source: String, phase: String) async -> Case {
        func failed(_ status: String, _ errors: [String], ms: Int = 0) -> Case {
            Case(name: name, phase: phase, buildStatus: status, errors: errors, buildMs: ms, launchOutcome: "-", watchEnd: "-", healthy: false)
        }
        let project: Project
        do {
            project = try store.create(name: "FW E2E \(name)")
            try store.replaceSources(of: project.id, with: [("App.swift", source)])
        } catch { return failed("setupFailed", ["\(error)"]) }
        defer { try? store.delete(project.id) }

        let clock = ContinuousClock()
        let started = clock.now
        guard let outcome = await model.build(projectID: project.id, launch: false) else { return failed("refused", []) }
        let ms = Int(started.duration(to: clock.now).components.seconds * 1000
                     + started.duration(to: clock.now).components.attoseconds / 1_000_000_000_000_000)
        guard outcome.succeeded, outcome.guest != nil else {
            let errors = outcome.diagnostics.filter { $0.severity == .error }.prefix(5).map { "\($0.file ?? "?"):\($0.line): \($0.message)" }
            return failed(outcome.status.rawValue, errors.isEmpty ? [outcome.message ?? ""] : Array(errors), ms: ms)
        }
        let folder = runsRoot.appendingPathComponent("\(FrameworkProbeCollector.runFolderName(at: Date()))-fwe2e-\(name)")
        guard let record = await model.launchOnce(build: outcome, runDirectory: folder) else {
            return failed("launchRefused", [], ms: ms)
        }
        var end = GuestWatchEnd.exited
        if record.outcome == .launched {
            end = await model.launcher.watch(for: Self.watchWindow)
            _ = await model.launcher.stopLatestAndWait()
            await model.launcher.awaitCapture()
        }
        let outcomeClass = AgentAppCheck.classify(launch: model.launcher.lastRecord ?? record, end: end, stopRequestedByCheck: end == .windowElapsed)
        return Case(name: name, phase: phase, buildStatus: outcome.status.rawValue, errors: [], buildMs: ms,
                    launchOutcome: record.outcome.rawValue, watchEnd: "\(end)",
                    healthy: record.outcome == .launched && outcomeClass == .running && end == .windowElapsed)
    }

    // MARK: Apps

    struct App { let name: String; let source: String }

    private static func app(_ name: String, imports: String, body: String, helpers: String = "") -> App {
        App(name: name, source: """
        import SwiftUI
        \(imports)

        @main
        struct \(name)App: App {
            var body: some Scene { WindowGroup { RootView() } }
        }
        \(helpers)
        struct RootView: View {
            var body: some View {
                VStack(spacing: 12) {
                    Text("\(name)").font(.largeTitle)
                    \(body)
                }
                .padding()
            }
        }
        """)
    }

    static let apps: [App] = [
        app("AVFoundation", imports: "import AVFoundation",
            body: "Text(\"player rate \\(AVPlayer(url: URL(string: \"https://example.invalid/a.mp4\")!).rate), voices \\(AVSpeechSynthesisVoice.speechVoices().count)\")"),
        app("AVKit", imports: "import AVKit", body: "VideoPlayer(player: AVPlayer()).frame(height: 160)"),
        app("Vision", imports: "import Vision",
            body: "Text(\"languages \\((try? VNRecognizeTextRequest().supportedRecognitionLanguages().count) ?? -1)\")"),
        app("CoreML", imports: "import CoreML", body: "Text(\"compute units \\(MLModelConfiguration().computeUnits.rawValue)\")"),
        app("MapKit", imports: "import MapKit", body: "Map(initialPosition: .automatic).frame(height: 200)"),
        app("PhotosUI", imports: "import PhotosUI",
            body: "PhotosPicker(selection: Binding<PhotosPickerItem?>.constant(nil), matching: .images) { Text(\"Choose a photo\") }"),
        app("Speech", imports: "import Speech",
            body: "Text(\"speech status \\(SFSpeechRecognizer.authorizationStatus().rawValue), available \\(SFSpeechRecognizer()?.isAvailable ?? false)\")"),
        app("CoreLocation", imports: "import CoreLocation",
            body: "Text(\"location status \\(CLLocationManager().authorizationStatus.rawValue)\")"),
        app("Charts", imports: "import Charts",
            body: "Chart { BarMark(x: .value(\"Day\", \"Mon\"), y: .value(\"Count\", 3)); LineMark(x: .value(\"Day\", \"Mon\"), y: .value(\"Count\", 3)) }.frame(height: 160)"),
        app("Contacts", imports: "import Contacts",
            body: "Text(\"contacts status \\(CNContactStore.authorizationStatus(for: .contacts).rawValue)\")"),
        app("EventKit", imports: "import EventKit",
            body: "Text(\"calendar status \\(EKEventStore.authorizationStatus(for: .event).rawValue), reminders \\(EKEventStore.authorizationStatus(for: .reminder).rawValue)\")"),
        app("WebKit", imports: "import WebKit", body: "OfflineWebView().frame(height: 160)",
            helpers: """
            struct OfflineWebView: UIViewRepresentable {
                func makeUIView(context: Context) -> WKWebView {
                    let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
                    view.loadHTMLString("<p>hello</p>", baseURL: nil)
                    return view
                }
                func updateUIView(_ view: WKWebView, context: Context) {}
            }
            """),
        app("SpriteKit", imports: "import SpriteKit",
            body: "SpriteView(scene: SKScene(size: CGSize(width: 200, height: 200))).frame(height: 160)"),
        app("SceneKit", imports: "import SceneKit",
            body: "SceneView(scene: SCNScene(), options: [.allowsCameraControl]).frame(height: 160)"),
        app("NaturalLanguage", imports: "import NaturalLanguage",
            body: "Text(\"language \\(NLLanguageRecognizer.dominantLanguage(for: \"Hello there, how are you\")?.rawValue ?? \"?\")\")"),
        app("CoreHaptics", imports: "import CoreHaptics",
            body: "Text(\"haptics \\(CHHapticEngine.capabilitiesForHardware().supportsHaptics)\")"),
        // P-12: links UNUserNotificationCenter and both trigger kinds; the button (never tapped) is what a reminder app
        // does, so no permission prompt appears.
        app("UserNotifications", imports: "import UserNotifications",
            body: "Text(\"interval \\(Int(Reminder.trigger.timeInterval)) s\"); Button(\"Remind me\") { Task { await Reminder.schedule() } }",
            helpers: """
            enum Reminder {
                static let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
                static func schedule() async {
                    let center = UNUserNotificationCenter.current()
                    guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
                    let content = UNMutableNotificationContent()
                    content.title = "Reminder"
                    content.sound = .default
                    var morning = DateComponents()
                    morning.hour = 9
                    try? await center.add(UNNotificationRequest(identifier: "reminder", content: content, trigger: trigger))
                    try? await center.add(UNNotificationRequest(identifier: "daily", content: content,
                                                                trigger: UNCalendarNotificationTrigger(dateMatching: morning, repeats: true)))
                }
            }
            """),
    ]
}
#endif
