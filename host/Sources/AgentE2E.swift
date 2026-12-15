#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-agent-e2e [-agent-e2e-hold <seconds>]`): the agent screens end to end with a
/// `ScriptedBackend`, the real tools and the real `BuildService`. Nothing touches the network or a key.
///
/// Script: read the design guide's `overview` and look up `documentation/swiftui/list` (a stub fetcher serves it), then write `App.swift` and a `ContentView.swift` holding a type error, build (expect one error mapped to
/// that line); rewrite `ContentView.swift` with the fix, build; then write `data.json` (a stub downloader serves
/// `tiny.png` from `fixture.invalid`, never the network), rewrite `ContentView.swift` to load both from the bundle and
/// build; rewrite `data.json` alone and build again, which must skip the compile and only repackage; end the turn.
/// The simulator's stub guest runs no code, so the check is on the packaged `.app` and `agent.json`, not on output.
/// The run must end `.succeeded`, with exactly one launch (the final build's), counted from the launcher's record sink.
/// The run starts through the normal "New with Agent" path (`agentDemo`), so the editor with the chat sheet is what gets captured.
///
/// The agent-check banner (`GuestLauncher.agentCheck`) must be up during the final check, say Done when the check
/// leaves the app open, and be gone once its hold is over. A `shot-check` marker is dropped while the final check's
/// window runs (not held: the check runs on its own clock), so the script can capture the banner.
///
/// Writes `Documents/agent-e2e/agent-e2e.json`, a copy of the run's `agent.json`, a `shot-final` marker (held
/// for `-agent-e2e-hold` seconds so the script can capture the screen) and finally `DONE`.
@MainActor
final class AgentE2EScenario: ScriptedScenario {
    static let flag = "-agent-e2e"
    static let holdFlag = "-agent-e2e-hold"
    /// Names the project "Agent E2E Counter" (see `AgentProjectName`).
    static let prompt = "Agent E2E counter with a plus button"
    static let projectName = "Agent E2E Counter"
    static let timeout: Duration = .seconds(600)
    static let poll: Duration = .milliseconds(500)

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let outcome: String
        let outcomeDetail: String?
        let turns: Int
        let failedBuilds: Int
        let builds: [AgentE2EBuild]
        let expectedErrorLine: Int
        let launchCount: Int
        let runFolder: String?
        let designGuideReads: Int?
        let docsLookups: Int?
        let webReads: Int?
        let webSearches: Int?
        let packagedAssets: [String]
        let downloads: [AssetDownloadRecord]
        let assetsWritten: [AssetWriteRecord]
        let checkIndicator: AgentE2ECheckIndicator
        let liveProgress: AgentE2ELiveProgress
        let attachments: [AttachmentRef]
        let addedToApp: [AddedToAppRecord]
        let imageBlocksInFirstRequest: Int
        let screenshot: AgentE2EScreenshotEvidence
        let packages: AgentE2EPackageEvidence
        /// The folder asset, compiled catalog and package resource bundle found in the last packaged `.app`.
        let resources: AgentE2EResourcesEvidence
        /// `rename_app` evidence: the saved project name and whether the feed has the "Renamed to" row.
        let renamedProjectName: String?
        let sawRenamedRow: Bool
        /// `grep_files` evidence: the result the backend received for the scripted search.
        let grepResult: String?
        /// `update_notes` evidence: the notes on disk, the feed row, and whether a brand-new chat's first message carried them.
        let notesOnDisk: String?
        let sawNotesRow: Bool
        let newChatSawNotes: Bool
    }

    /// How often the banner state is sampled, and how long it may outlive the check (its Done hold plus slack).
    static let checkSample: Duration = .milliseconds(50)
    static let checkClearTimeout: Duration = .seconds(10)
    /// How long the scripted model "types" each 80-character chunk of a file, so the live card is up for several samples.
    static let typingDelay: Duration = .milliseconds(40)
    static let liveShotLines = 8

    let openProjectID: UUID? = nil
    var agentDemo: AgentDemoStart? { .run(Self.prompt) }

    private let model: ProjectBuildModel
    private let output: URL
    private let runsRoot: URL
    private let hold: Duration
    private let startedAt = Date()
    private var builds: [AgentE2EBuild] = []
    private let probe: LaunchProbe
    /// Launches the chat asked for after the request ended; the final check leaves the app open, so none.
    private var postRequestLaunches = 0
    private var setupError: String?
    private var sawFinalCheck = false
    private var sawDone = false
    private let store: ProjectStore
    /// The chat the request runs in, for sampling the live card and reading the log it kept.
    private var session: AgentChatSession?
    private var sawLiveCards: [String] = []
    private var markedLiveCard = false
    /// The scripted backend, kept so the first request's image blocks can be counted.
    private var backend: ScriptedBackend?
    /// The picture and the JSON file attached to the first message, staged and waiting for the chat to commit them.
    private(set) var stagedAttachments: [StagedAttachment] = []

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> AgentE2EScenario? {
        guard args.contains(flag) else { return nil }
        let hold = args.firstIndex(of: holdFlag).flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil } ?? 0
        return AgentE2EScenario(store: store, documents: documents, hold: .seconds(hold), model: model)
    }

    private init(store: ProjectStore, documents: URL, hold: Duration, model: ProjectBuildModel) {
        self.model = model
        self.store = store
        // The editor root is mounted, so its real guest cover presents; the probe only records.
        probe = LaunchProbe(launcher: model.launcher, presents: false)
        self.hold = hold
        output = documents.appendingPathComponent("agent-e2e")
        runsRoot = documents.appendingPathComponent("runs")
        let fm = FileManager.default
        try? fm.removeItem(at: output)
        do { try fm.createDirectory(at: output, withIntermediateDirectories: true) } catch { setupError = "\(error)" }
        for stale in store.list().projects where Self.isE2EProject(stale.name) { try? store.delete(stale.id) }
        Self.resetPackageCaches()
        stagedAttachments = Self.stageAttachments(in: output)
        Task { await self.finish() }
        Task { await self.sampleCheckBanner() }
        Task { await self.sampleLiveWrite() }
    }

    /// `shot.png` (drawn with Core Graphics) and `list.json`, staged the way the composer stages a picked file.
    private static func stageAttachments(in output: URL) -> [StagedAttachment] {
        let source = output.appendingPathComponent("attachment-src")
        let staging = output.appendingPathComponent("attachment-staging")
        try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 40)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 40))
            UIColor.white.setFill()
            context.fill(CGRect(x: 8, y: 8, width: 24, height: 24))
        }
        let image = source.appendingPathComponent(Script.attachedImage)
        let json = source.appendingPathComponent(Script.attachedJSON)
        try? picture.pngData()?.write(to: image)
        try? Script.attachedJSONData.write(to: json)
        return [image, json].compactMap { url in
            try? ProjectAttachmentStore.stage(from: url, originalName: url.lastPathComponent, into: staging).get()
        }
    }

    /// The `run(screenshot: true)` call's result as the backend received it, and the records `agent.json` kept.
    private func screenshotEvidence(_ record: AgentRunRecord?) -> AgentE2EScreenshotEvidence {
        AgentE2EScreenshotEvidence.inspect(requests: (backend?.requests ?? []).map(\.messages), toolUseID: Script.screenshotCallID,
                                           records: record?.screenshots)
    }

    /// The text of the tool result the backend received for `toolUseID`, from its last request.
    private func toolResult(_ toolUseID: String) -> String? {
        backend?.requests.last?.messages.flatMap(\.content).compactMap { block -> String? in
            if case .toolResult(let id, let text, _, _, _) = block, id == toolUseID { text } else { nil }
        }.first
    }

    /// Image blocks the backend's first request carried: the attached picture, expanded for the API.
    private func imageBlocksInFirstRequest() -> Int {
        guard let first = backend?.requests.first else { return 0 }
        return first.messages.flatMap(\.content).filter {
            if case .opaque(let value) = $0, value["type"] == .string("image") { return true }
            return false
        }.count
    }

    /// Records each file the chat's live card showed while the scripted backend typed it, and drops a `shot-live-write`
    /// marker the first time, so the script can capture the card on screen.
    private func sampleLiveWrite() async {
        let deadline = ContinuousClock.now + Self.timeout
        while ContinuousClock.now < deadline {
            if let live = session?.stream.liveWrite, let name = live.name {
                if !sawLiveCards.contains(name) { sawLiveCards.append(name) }
                // Marked once the card has a few lines on it, so the capture has something to show.
                if !markedLiveCard, live.lineCount >= Self.liveShotLines {
                    markedLiveCard = true
                    FileManager.default.createFile(atPath: output.appendingPathComponent("shot-live-write").path, contents: Data())
                }
            }
            try? await Task.sleep(for: Self.checkSample)
        }
    }

    /// The scripted writes against the thread's log and the pre-request snapshot: the log's line counts must be what
    /// `LineDiff` says for each write.
    private func liveProgress() -> AgentE2ELiveProgress {
        // An edit_file is the scripted text before it with the edits applied.
        var scriptedText: [String: String] = [:]
        let scripted = Script.steps.flatMap { step -> [AgentE2ELiveProgress.ScriptedWrite] in
            guard case .turn(let turn) = step else { return [] }
            return turn.content.compactMap { block in
                guard case .toolUse(_, let tool, let input, _) = block, let name = input?["name"]?.stringValue else { return nil }
                let contents: String?
                switch tool {
                case "write_file": contents = input?["contents"]?.stringValue
                case AgentTools.editFileName: contents = Self.applyingScriptedEdits(input, to: scriptedText[name])
                default: contents = nil
                }
                guard let contents else { return nil }
                scriptedText[name] = contents
                return AgentE2ELiveProgress.ScriptedWrite(name: name, contents: contents)
            }
        }
        var snapshot: [String: String] = [:]
        if let id = session?.projectID, let n = AgentSnapshotStore(store: store, projectID: id).available().first {
            let folder = store.directory(id).appendingPathComponent("agent/snapshots/\(n)")
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".swift") {
                snapshot[name] = try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            }
        }
        let log = session?.chat.thread?.requests.first?.log ?? []
        return AgentE2ELiveProgress.evaluate(scripted: scripted, snapshot: snapshot, log: log, sawLiveCards: sawLiveCards)
    }

    private static func applyingScriptedEdits(_ input: JSONValue?, to text: String?) -> String? {
        guard let text, case .array(let items)? = input?["edits"] else { return nil }
        let edits = items.compactMap { item -> FileEdit? in
            guard let old = item["old_text"]?.stringValue, let new = item["new_text"]?.stringValue else { return nil }
            return FileEdit(oldText: old, newText: new)
        }
        return try? FileEdits.apply(edits, to: text).get()
    }

    /// Records what the cover's banner showed while the request ran.
    private func sampleCheckBanner() async {
        let deadline = ContinuousClock.now + Self.timeout
        while ContinuousClock.now < deadline {
            if let check = model.launcher.agentCheck, check.isFinal {
                if case .checking = check.phase, !sawFinalCheck {
                    sawFinalCheck = true
                    FileManager.default.createFile(atPath: output.appendingPathComponent("shot-check").path, contents: Data())
                }
                if check.phase == .done { sawDone = true }
            }
            try? await Task.sleep(for: Self.checkSample)
        }
    }

    /// "Agent E2E Counter", or that name with a numeric suffix left by an earlier launch.
    private static func isE2EProject(_ name: String) -> Bool {
        name == projectName || name == Script.renamedTo || (name.hasPrefix(projectName + " ") && Int(name.dropFirst(projectName.count + 1)) != nil)
    }

    /// Where the build pipeline keeps package sources and compiled modules.
    private static var cachesRoot: URL { BuildPaths.live().caches.resolvingSymlinksInPath() }

    /// The fixture packages' sources and every compiled package module, so a run starts cold and its first package build
    /// really compiles (an earlier launch's cache would hide the compile rows).
    private static func resetPackageCaches() {
        let fm = FileManager.default
        try? fm.removeItem(at: cachesRoot.appendingPathComponent("Packages/\(StubPackageFetcher.owner)"))
        for name in (try? fm.contentsOfDirectory(atPath: cachesRoot.path)) ?? [] where name.hasPrefix("PackageBuilds-") {
            try? fm.removeItem(at: cachesRoot.appendingPathComponent(name))
        }
    }

    /// The agent's wiring: the scripted backend, the real builder (wrapped to record each build), the real final check.
    lazy var kit: AgentKit = AgentKit(
        makeBackend: { [unowned self] _, _ in
            let scripted = ScriptedBackend(Script.steps, streamsToolInput: true, chunkDelay: Self.typingDelay)
            backend = scripted
            return scripted
        },
        makeBuilder: { [unowned self] in RecordingBuilder(inner: AgentBuildAdapter(model: model), model: model) { self.builds.append($0) } },
        launch: { [unowned self] in
            // The final check already launched the app; a launch here is the old double launch.
            postRequestLaunches += 1
            await model.launchLastBuild()
        },
        runsRoot: runsRoot,
        makeAppRunner: AgentKit.appRunner(model: model),
        chatCreated: { [unowned self] in session = $0 },
        // The real bundled guide (so the resource folder is checked too); docs come from a stub, never the network.
        reference: AgentReference(guide: BundleDesignGuideProvider(),
                                  docs: AppleDocsLookup(fetcher: Script.docsFetcher, cache: MemoryDocsCache())),
        assets: AssetDownloader(fetcher: StubAssetFetcher(png: Script.tinyPNG), resolver: StubResolver()),
        // Pages and search results come from stubs, never the network or a real key.
        web: AgentWeb(reader: WebPageReader(fetcher: StubWebFetcher(), cache: MemoryWebCache()),
                      search: BraveSearchClient(transport: StubBraveTransport(), key: { "stub-key" })),
        // GitHub's tags and archives come from the bundled fixture packages, never the network.
        packages: .github(fetcher: StubPackageFetcher(), resolver: StubResolver(), caches: Self.cachesRoot),
        hasSearchKey: { true })

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    // MARK: Finishing

    private func finish() async {
        let deadline = ContinuousClock.now + Self.timeout
        var found: (record: AgentRunRecord, folder: URL)?
        while found == nil, ContinuousClock.now < deadline {
            found = latestRecord()
            if found == nil { try? await Task.sleep(for: Self.poll) }
        }
        // agent.json is written before the final check launches; give a successful run time to finish it.
        while found?.record.outcome == "succeeded", probe.launchCount == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: Self.poll)
        }
        // The final check runs its window after the launch, then holds Done: the banner must be gone after that.
        let clearDeadline = ContinuousClock.now + .seconds(AgentRunner.finalCheckSeconds) + Self.checkClearTimeout
        while model.launcher.agentCheck != nil, ContinuousClock.now < clearDeadline {
            try? await Task.sleep(for: Self.checkSample)
        }
        // The live-write evidence reads the pre-request snapshot, which the new chat's own first snapshot would replace.
        let live = liveProgress()
        write(found, live: live, newChatSawNotes: await newChatSawNotes())
        model.launcher.back()
        try? await Task.sleep(for: UIDemo.settle)
        await mark("shot-final")
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }

    private func latestRecord() -> (record: AgentRunRecord, folder: URL)? {
        latestAgentRecord(runsRoot: runsRoot, prompt: Self.prompt, since: startedAt)
    }

    /// A brand-new chat on the finished project, backed by a recording stub: whether its first user message has the notes.
    private func newChatSawNotes() async -> Bool {
        guard let projectID = session?.projectID else { return false }
        let probe = ScriptedBackend((0..<3).map { _ in
            .turn(AgentTurn(content: [.text("ok")], stopReason: .endTurn, usage: TokenUsage(), servedModel: DemoModelID.opus))
        })
        let fresh = AgentChat(store: store, projectID: projectID, builder: NoBuilder(), isKnownSymbol: { _ in true }, backend: { _ in probe })
        try? fresh.load()
        try? fresh.newChat(model: DemoModelID.opus)
        _ = try? await fresh.send("hello from a new chat", model: DemoModelID.opus)
        let first = probe.requests.first?.messages.first { $0.role == .user }?.content.compactMap { block -> String? in
            if case .text(let text) = block { text } else { nil }
        }.joined(separator: "\n")
        return first?.contains("Project notes:\n" + Script.notesText) == true
    }

    private func write(_ found: (record: AgentRunRecord, folder: URL)?, live: AgentE2ELiveProgress, newChatSawNotes: Bool) {
        let record = found?.record
        let packaged = packagedAssets()
        let evidence = AgentE2EAssetEvidence(
            packagedFiles: packaged, expectedFiles: ["data.json": Data(Script.deck4.utf8), "tiny.png": Script.tinyPNG],
            downloads: record?.downloads ?? [], expectedDownloads: Script.expectedDownloads,
            assetsWritten: record?.assetsWritten ?? [])
        let packageResult = packageEvidence(record, log: session?.chat.thread?.requests.first?.log)
        let resourcesResult = AgentE2EResourcesEvidence.inspect(
            app: URL(fileURLWithPath: model.lastOutcome?.guest?.appPath ?? "/nonexistent"), expectedDeck: Data(Script.deckFolder.utf8),
            compiledNames: packageResult.compiledNames,
            greetKitPinned: record?.packages?.contains { $0.url.lowercased() == Script.greetKitURL.lowercased() } == true)
        var verdict = AgentE2EVerdict.evaluate(
            builds: builds, outcome: record?.outcome ?? "no run record", failedBuilds: record?.failedBuilds ?? -1,
            launchCount: probe.launchCount, postRequestLaunches: postRequestLaunches,
            expectedErrorFile: "ContentView.swift", expectedErrorLine: Script.brokenLine,
            designGuideReads: record?.designGuideReads, docsLookups: record?.docsLookups,
            webReads: record?.webReads?.count, webSearches: record?.webSearches?.count,
            events: found.map { Self.progressEvents(in: $0.folder) } ?? [], assets: evidence,
            checkIndicator: checkIndicator, liveProgress: live, attachments: attachmentEvidence,
            screenshot: screenshotEvidence(record), packages: packageResult, resources: resourcesResult)
        let savedName = session.flatMap { try? store.load($0.projectID).displayName }
        let sawRenamedRow = (session?.chat.thread?.requests.first?.log ?? []).contains { $0.kind == .renamedApp(name: Script.renamedTo) }
        if savedName != Script.renamedTo { verdict.reasons.append("rename_app left the project named \(savedName ?? "nil"), expected \(Script.renamedTo)"); verdict.pass = false }
        if !sawRenamedRow { verdict.reasons.append("no renamedApp feed row in the log"); verdict.pass = false }
        let notesOnDisk = session.flatMap { ProjectNotes(projectDir: store.directory($0.projectID)).read() }
        let sawNotesRow = (session?.chat.thread?.requests.first?.log ?? []).contains { $0.kind == .updatedNotes }
        if notesOnDisk != Script.notesText { verdict.reasons.append("update_notes left \(notesOnDisk ?? "no notes") on disk"); verdict.pass = false }
        if !sawNotesRow { verdict.reasons.append("no updatedNotes feed row in the log"); verdict.pass = false }
        if !newChatSawNotes { verdict.reasons.append("a new chat's first message did not carry the notes"); verdict.pass = false }
        let editResult = toolResult(Script.editCallID)
        if editResult?.hasPrefix("Wrote ContentView.swift") != true {
            verdict.reasons.append("edit_file returned \(editResult ?? "nothing"), expected it to write ContentView.swift"); verdict.pass = false
        }
        let grepResult = toolResult(Script.grepCallID)
        if grepResult?.range(of: #"^ContentView\.swift:\d+: .*count"#, options: .regularExpression) == nil {
            verdict.reasons.append("grep_files returned \(grepResult ?? "nothing"), expected a ContentView.swift:N: hit")
            verdict.pass = false
        }
        // P-12 `reminder`: the reminder file is in the project and the build that added it succeeded.
        let reminder = session.flatMap { try? store.read(file: Script.reminderName, in: $0.projectID) }
        if reminder?.contains("UNTimeIntervalNotificationTrigger(timeInterval: 5") != true || builds.last?.succeeded != true {
            verdict.reasons.append("the reminder app (\(Script.reminderName)) wasn't written or didn't build"); verdict.pass = false
        }
        if let setupError { verdict.reasons.append("setup failed: \(setupError)"); verdict.pass = false }
        let result = Result(pass: verdict.pass, reasons: verdict.reasons, device: UIDevice.current.model,
                            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                            outcome: record?.outcome ?? "no run record", outcomeDetail: record?.outcomeDetail,
                            turns: record?.turns ?? 0, failedBuilds: record?.failedBuilds ?? 0, builds: builds,
                            expectedErrorLine: Script.brokenLine, launchCount: probe.launchCount,
                            runFolder: found?.folder.lastPathComponent,
                            designGuideReads: record?.designGuideReads, docsLookups: record?.docsLookups,
                            webReads: record?.webReads?.count, webSearches: record?.webSearches?.count,
                            packagedAssets: packaged.keys.sorted(), downloads: record?.downloads ?? [],
                            assetsWritten: record?.assetsWritten ?? [], checkIndicator: checkIndicator,
                            liveProgress: live, attachments: record?.attachments ?? [],
                            addedToApp: record?.addedToApp ?? [], imageBlocksInFirstRequest: imageBlocksInFirstRequest(),
                            screenshot: screenshotEvidence(record), packages: packageResult, resources: resourcesResult,
                            renamedProjectName: savedName, sawRenamedRow: sawRenamedRow, grepResult: grepResult,
                            notesOnDisk: notesOnDisk, sawNotesRow: sawNotesRow, newChatSawNotes: newChatSawNotes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("agent-e2e.json")) }
        try? model.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        if let found {
            for name in [AgentRunFiles.recordName, AgentRunFiles.progressName] {
                try? FileManager.default.copyItem(at: found.folder.appendingPathComponent(name),
                                                  to: output.appendingPathComponent(name))
            }
        }
    }

    /// `agent.json`'s packages, the feed's compile rows, and whether the last linked app holds the package's marker string.
    private func packageEvidence(_ record: AgentRunRecord?, log: [AgentLogEntry]?) -> AgentE2EPackageEvidence {
        let names = (log ?? []).compactMap { entry -> String? in
            if case .compiledPackage(let name, _, _, _) = entry.kind { name } else { nil }
        }
        return AgentE2EPackageEvidence(records: record?.packages, compiledNames: names,
                                       executableHasPackageCode: appHolds(Data(Script.packageMarker.utf8)))
    }

    /// Whether any file at the top of the last packaged `.app` (the executable) contains `needle`.
    private func appHolds(_ needle: Data) -> Bool {
        guard let app = model.lastOutcome?.guest?.appPath else { return false }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: app)) ?? []
        return files.contains { name in
            (try? Data(contentsOf: URL(fileURLWithPath: app).appendingPathComponent(name), options: .mappedIfSafe))?.range(of: needle) != nil
        }
    }

    private var attachmentEvidence: AgentE2EAttachmentEvidence {
        let record = latestRecord()?.record
        return AgentE2EAttachmentEvidence(
            attachments: record?.attachments ?? [], addedToApp: record?.addedToApp ?? [],
            imageBlocksInFirstRequest: imageBlocksInFirstRequest(), packagedFiles: packagedAssets(),
            expectedImage: Script.attachedImage, expectedAdded: Script.attachedJSON, expectedAddedData: Script.attachedJSONData)
    }

    private var checkIndicator: AgentE2ECheckIndicator {
        AgentE2ECheckIndicator(sawFinalCheck: sawFinalCheck, sawDone: sawDone, clearedAfter: model.launcher.agentCheck == nil)
    }

    /// The asset files the last build packaged at the root of its guest `.app`, by name.
    private func packagedAssets() -> [String: Data] {
        guard let app = model.lastOutcome?.guest?.appPath else { return [:] }
        var found: [String: Data] = [:]
        for name in ["data.json", "tiny.png", Script.attachedJSON, Script.attachedImage] {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: app).appendingPathComponent(name)) { found[name] = data }
        }
        return found
    }

    /// Drops a marker file, then holds so the script can capture the screen.
    private func mark(_ name: String) async {
        FileManager.default.createFile(atPath: output.appendingPathComponent(name).path, contents: Data())
        try? await Task.sleep(for: hold)
    }

    /// Every event the run's `progress.jsonl` lines carry, in order.
    private static func progressEvents(in folder: URL) -> [String] {
        guard let text = try? String(contentsOf: folder.appendingPathComponent(AgentRunFiles.progressName), encoding: .utf8)
        else { return [] }
        return text.split(separator: "\n").flatMap { line in
            (try? JSONDecoder().decode(AgentProgressLine.self, from: Data(line.utf8)))?.events ?? []
        }
    }
}

/// An in-memory docs cache for scripted runs, so nothing is written to the device's caches.
final class MemoryDocsCache: DocsCaching, @unchecked Sendable {
    private let lock = NSLock()
    private var pages: [String: DocsPage] = [:]
    func get(_ path: String) -> DocsPage? { lock.withLock { pages[path] } }
    func put(_ path: String, _ page: DocsPage) { lock.withLock { pages[path] = page } }
}

/// Answers every docs fetch with one synthetic DocC page (invented text, no network).
struct StubDocsFetcher: DocsFetching {
    func fetch(_ url: URL) async throws -> (status: Int, data: Data) {
        let page = #"{"metadata":{"title":"List","roleHeading":"Structure","modules":[{"name":"SwiftUI"}]},"abstract":[{"type":"text","text":"A scrolling container of rows (stub)."}]}"#
        return (200, Data(page.utf8))
    }
}

/// Serves one invented article for any page URL (no network).
struct StubWebFetcher: WebPageFetching {
    static let html = """
    <!doctype html><html><head><title>Tide tables (stub)</title></head><body><article><h1>Tide tables</h1>
    <p>This invented page explains how harbour authorities publish tide predictions: high and low water times, heights in metres, and a seven-day outlook for each station. Apps usually read one station at a time and cache the result for an hour, since the tables only change when the gauges are recalibrated.</p>
    <p>A good display shows the next high and low water, the current height as a gentle curve, and the source with its update time, so a sailor can judge how much to trust it.</p>
    </article></body></html>
    """
    func fetch(_ url: URL) async -> Result<FetchedPage, WebReadError> {
        .success(FetchedPage(finalURL: url, kind: .html, text: Self.html, bytes: Self.html.utf8.count))
    }
}

/// An in-memory page cache for scripted runs, so nothing is written to the device's caches.
final class MemoryWebCache: WebPageCaching, @unchecked Sendable {
    private let lock = NSLock()
    private var store: [String: PageDocument] = [:]
    func get(_ url: String) -> PageDocument? { lock.withLock { store[FileWebPageCache.key(url)] } }
    func put(requested: String, document: PageDocument) {
        lock.withLock { store[FileWebPageCache.key(requested)] = document; store[FileWebPageCache.key(document.finalURL)] = document }
    }
}

/// Answers every Brave search with one canned result (invented text, no network).
struct StubBraveTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        let body = #"{"web":{"results":[{"title":"Tide tables (stub)","url":"https://tides.example.org/tables","description":"Invented tide prediction tables for the scripted run."}]}}"#
        let response = HTTPURLResponse(url: request.url ?? URL(fileURLWithPath: "/"), statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (response, AsyncThrowingStream { $0.yield(Data(body.utf8)); $0.finish() })
    }
}

/// Serves one fixed PNG for any URL, so the scripted run downloads without the network.
struct StubAssetFetcher: AssetFetching {
    let png: Data
    func get(_ url: URL) async throws -> AssetHop {
        let body = png
        let chunks = AsyncThrowingStream<Data, Error> { continuation in
            continuation.yield(body)
            continuation.finish()
        }
        return .body(status: 200, contentLength: body.count, chunks: chunks, remoteAddress: { StubResolver.address })
    }
}

/// Resolves every name to one public address, so the URL guard passes without DNS.
struct StubResolver: HostResolving {
    static let address = IPAddress.parseLiteral("93.184.216.34")!
    func resolve(_ host: String) async throws -> [IPAddress] { [Self.address] }
}

/// The newest `agent.json` under `runs/` for `prompt`, written since `since`.
@MainActor
private func latestAgentRecord(runsRoot: URL, prompt: String, since: Date) -> (record: AgentRunRecord, folder: URL)? {
    let fm = FileManager.default
    let folders = (try? fm.contentsOfDirectory(at: runsRoot, includingPropertiesForKeys: nil)) ?? []
    return folders.filter { $0.lastPathComponent.contains("-agent-") }.compactMap { folder in
        let file = folder.appendingPathComponent(AgentRunFiles.recordName)
        guard let data = try? Data(contentsOf: file), let record = try? AgentRunRecord.decode(data),
              record.prompt == prompt,
              let modified = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
              modified >= since else { return nil }
        return (record, folder)
    }.max { $0.folder.lastPathComponent < $1.folder.lastPathComponent }
}

/// Builds through the real adapter and records what each build did, for the verdict.
@MainActor
private final class RecordingBuilder: AgentBuilding, AgentAppLaunching {
    private let inner: AgentBuildAdapter
    private let model: ProjectBuildModel
    private let record: (AgentE2EBuild) -> Void

    init(inner: AgentBuildAdapter, model: ProjectBuildModel, record: @escaping (AgentE2EBuild) -> Void) {
        self.inner = inner; self.model = model; self.record = record
    }

    func build(projectID: UUID) async -> AgentBuildResult { await buildReport(projectID: projectID).result }

    func buildReport(projectID: UUID) async -> AgentBuildReport {
        let report = await inner.buildReport(projectID: projectID)
        var errors: [Diagnostic] = []
        if case .failed(let diagnostics) = report.result { errors = diagnostics.filter { $0.severity == .error } }
        record(AgentE2EBuild(succeeded: report.result == .succeeded, errorCount: errors.count,
                             firstErrorFile: errors.first?.file, firstErrorLine: errors.first?.line,
                             hasGuest: model.lastOutcome?.guest != nil, compileSkipped: model.lastOutcome?.compileSkipped,
                             compiledPackages: report.compiled.map(\.name)))
        return report
    }

    // The final check launches through the inner adapter.
    func beginRequest() { inner.beginRequest() }
    func peekRequestBuild() -> BuildOutcome? { inner.peekRequestBuild() }
    func launchForCheck(_ build: BuildOutcome, runDirectory: URL, shotAtMs: Int?, agentCheck: GuestAgentCheck) async -> GuestLaunchRecord? {
        await inner.launchForCheck(build, runDirectory: runDirectory, shotAtMs: shotAtMs, agentCheck: agentCheck)
    }
    func markLaunched(_ build: BuildOutcome) { inner.markLaunched(build) }
}

/// The scripted agent: break, fix, end the turn.
private enum Script {
    static let appSwift = """
    import SwiftUI

    @main
    struct AgentE2EApp: App {
        var body: some Scene {
            WindowGroup { ContentView() }
        }
    }

    """

    static let brokenContentView = """
    import SwiftUI

    struct ContentView: View {
        @State private var count = 0
        let label: Int = "plus"

        var body: some View {
            Button("\\(label) \\(count)") { count += 1 }
        }
    }

    """

    static let brokenLabel = "let label: Int = \"plus\""
    static let fixedLabel = "let label = \"plus\""

    /// 1-based line of the type error in `brokenContentView`.
    static let brokenLine = (brokenContentView.components(separatedBy: "\n").firstIndex { $0.contains("let label: Int") } ?? -1) + 1

    static let docsFetcher = StubDocsFetcher()

    /// Files attached to the first message: the picture is only looked at; the JSON is added to the app.
    static let attachedImage = "shot.png"
    static let attachedJSON = "list.json"
    static let attachedJSONData = Data(#"["a","b","c"]"#.utf8)

    /// A 1x1 PNG.
    static let tinyPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
    static let deck3 = #"["one","two","three"]"#
    static let deck4 = #"["one","two","three","four"]"#
    static let imageURL = "https://fixture.invalid/tiny.png"
    static let expectedDownloads = [AssetDownloadRecord(host: "fixture.invalid", bytes: tinyPNG.count, name: "tiny.png")]

    static let assetContentView = """
    import SwiftUI

    struct ContentView: View {
        @State private var count = 0
        let label = "plus"
        private let attached: Int = {
            guard let url = Bundle.main.url(forResource: "list", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode([String].self, from: data) else { return 0 }
            return decoded.count
        }()
        private let cards: [String] = {
            guard let url = Bundle.main.url(forResource: "data", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode([String].self, from: data) else { return [] }
            return decoded
        }()

        var body: some View {
            VStack {
                if let path = Bundle.main.path(forResource: "tiny", ofType: "png"), let image = UIImage(contentsOfFile: path) {
                    Image(uiImage: image)
                }
                Text("\\(attached) attached")
                Button("\\(label) \\(count) of \\(cards.count)") { count += 1 }
            }
        }
    }

    """

    /// `wordKitLinkedMarker` in the fixture package: a string only the package's code contains.
    static let packageMarker = "wordkit-fixture-code-linked-from-package"
    static let wordKitURL = "https://github.com/appwright-fixtures/WordKit"

    /// The asset view using WordKit: its marker line is printed by the app, and `wordKitLinkedMarker` lives only in the package.
    static let packageContentView = assetContentView
        .replacingOccurrences(of: "import SwiftUI\n", with: "import SwiftUI\nimport WordKit\n")
        .replacingOccurrences(of: "                Text(\"\\(attached) attached\")",
                              with: "                Text(\"WORDKIT-OK \\(summarize(\"the cat and the dog\").description) \\(wordKitLinkedMarker)\")\n                Text(\"\\(attached) attached\")")

    /// The same view after an edit that touches only the app, so the rebuild must not compile packages again. The edit
    /// adds the reminder button (P-12), so the build also compiles and links a UserNotifications app.
    static let editedPackageContentView = packageContentView
        .replacingOccurrences(of: "                Text(\"\\(attached) attached\")",
                              with: "                Text(\"\\(attached) attached\")\n                ReminderButton()")
        + "\n// edited after the package build\n"

    /// P-12 `reminder`: what an agent writes for "remind me in 5 seconds": ask for authorization, then schedule a 5 s
    /// time-interval notification. The stub runtime doesn't run guest code, so only the build is checked here.
    static let reminderName = "Reminder.swift"
    static let reminderSwift = """
    import SwiftUI
    import UserNotifications

    struct ReminderButton: View {
        @State private var status = "Not scheduled"

        var body: some View {
            VStack {
                Button("Remind me in 5 seconds") { Task { await schedule() } }
                Text(status).font(.footnote)
            }
        }

        private func schedule() async {
            let center = UNUserNotificationCenter.current()
            do {
                guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                    status = "Notifications are off"
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = "Reminder"
                content.body = "Five seconds are up."
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
                try await center.add(UNNotificationRequest(identifier: "reminder", content: content, trigger: trigger))
                status = "Scheduled"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    """

    /// P-16 resources: a folder asset, a string catalog (a greeting and a plural, in en and fr) and a package with a resource bundle.
    static let deckFolderPath = "Decks/deck.json"
    static let deckFolder = #"["a","b","c","d","e"]"#
    static let catalogName = "Localizable.xcstrings"
    static let catalog = #"""
    {
      "sourceLanguage" : "en",
      "strings" : {
        "greeting" : { "localizations" : {
          "en" : { "stringUnit" : { "state" : "translated", "value" : "Hello" } },
          "fr" : { "stringUnit" : { "state" : "translated", "value" : "Bonjour" } } } },
        "%lld items" : { "localizations" : {
          "en" : { "variations" : { "plural" : {
            "one" : { "stringUnit" : { "state" : "translated", "value" : "%lld item" } },
            "other" : { "stringUnit" : { "state" : "translated", "value" : "%lld items" } } } } },
          "fr" : { "variations" : { "plural" : {
            "one" : { "stringUnit" : { "state" : "translated", "value" : "%lld élément" } },
            "other" : { "stringUnit" : { "state" : "translated", "value" : "%lld éléments" } } } } } } }
      },
      "version" : "1.0"
    }
    """#
    static let resourceProbeName = "ResourceProbe.swift"
    static let resourceProbe = """
    import SwiftUI

    struct ResourceProbe: View {
        private let deckCount: Int = {
            guard let url = Bundle.main.url(forResource: "deck", withExtension: "json", subdirectory: "Decks"),
                  let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode([String].self, from: data) else { return 0 }
            return decoded.count
        }()

        var body: some View {
            VStack {
                Text("greeting")
                Text("\\(deckCount) cards in Decks")
                Text(String(localized: "\\(deckCount) items"))
            }
        }
    }

    """
    static let greetKitURL = "https://github.com/appwright-fixtures/GreetKit"
    static let greetProbeName = "GreetProbe.swift"
    static let greetProbe = """
    import SwiftUI
    import GreetKit

    struct GreetProbe: View {
        var body: some View {
            Text("GREETKIT-OK \\(Greeter.greeting) \\(Greeter.localizedHello) \\(greetKitLinkedMarker)")
        }
    }

    """

    static let editCallID = "e3"
    static let screenshotCallID = "s1"
    static let grepCallID = "gr1"
    static let renamedTo = "E2E Tides"
    static let notesText = "Purpose: an E2E counter with a plus button.\nDecision: no persistence."
    static let notesCallID = "nt1"

    static let steps: [ScriptedBackend.Step] = [
        turn([call("g1", "design_guide", #"{"topic":"overview"}"#),
              call("d1", "apple_docs", #"{"path":"documentation/swiftui/list"}"#),
              call("p1", "read_page", #"{"url":"https://tides.example.org/tables"}"#),
              call("q1", "web_search", #"{"query":"tide tables api"}"#)],
             usage: TokenUsage(input: 1_200, output: 80, cacheWrite: 2_400)),
        turn([write("w1", "App.swift", appSwift), write("w2", "ContentView.swift", brokenContentView), build("b1")],
             usage: TokenUsage(input: 1_800, output: 900, cacheWrite: 2_400)),
        // The fix is one line, so it is an edit_file: the build after it must pass.
        turn([editFile(editCallID, "ContentView.swift", old: brokenLabel, new: fixedLabel), build("b2")],
             usage: TokenUsage(input: 3_100, output: 420, cacheRead: 2_400)),
        // A search of the fixed sources: the result must be a File.swift:N: hit.
        turn([call(grepCallID, "grep_files", #"{"pattern":"count"}"#)],
             usage: TokenUsage(input: 3_120, output: 30, cacheRead: 2_400)),
        // The built app, run for two seconds with a screenshot: one image block and the Screen summary must come back.
        turn([call(screenshotCallID, "run", #"{"seconds":2,"screenshot":true}"#)],
             usage: TokenUsage(input: 3_150, output: 40, cacheRead: 2_400)),
        turn([call("v1", "view_attachment", JSONValue.object(["name": .string(attachedImage)]).serialized()),
              call("t1", "add_to_app", JSONValue.object(["attachment": .string(attachedJSON)]).serialized())],
             usage: TokenUsage(input: 3_200, output: 90, cacheRead: 2_400)),
        turn([writeAsset("a1", "data.json", deck3), download("a2", imageURL, "tiny.png"),
              write("w4", "ContentView.swift", assetContentView), build("b3")],
             usage: TokenUsage(input: 3_500, output: 500, cacheRead: 2_400)),
        turn([writeAsset("a3", "data.json", deck4), build("b4")],
             usage: TokenUsage(input: 3_600, output: 120, cacheRead: 2_400)),
        // WordKit needs TallyKit from 1.0.0 and TallyKit has 1.0.0, 1.1.0 and 2.0.0: the pin must be 1.1.0.
        turn([call("k1", "add_package", JSONValue.object(["url": .string(wordKitURL), "version": .string("from: 1.0.0")]).serialized())],
             usage: TokenUsage(input: 3_650, output: 60, cacheRead: 2_400)),
        turn([write("w5", "ContentView.swift", packageContentView), build("b5")],
             usage: TokenUsage(input: 3_800, output: 420, cacheRead: 2_400)),
        turn([write("w7", reminderName, reminderSwift), write("w6", "ContentView.swift", editedPackageContentView), build("b6")],
             usage: TokenUsage(input: 3_900, output: 60, cacheRead: 2_400)),
        // Resources: a folder asset and a string catalog, used by an app edit (no package compile).
        turn([writeAsset("r1", deckFolderPath, deckFolder), writeAsset("r2", catalogName, catalog),
              write("w8", resourceProbeName, resourceProbe),
              editFile("e8", "ContentView.swift", old: "ReminderButton()", new: "ReminderButton()\n                ResourceProbe()"),
              build("b7")],
             usage: TokenUsage(input: 3_920, output: 700, cacheRead: 2_400)),
        // A package with resources: the build compiles it and lays out its resource bundle.
        turn([call("k2", "add_package", JSONValue.object(["url": .string(greetKitURL), "version": .string("from: 1.0.0")]).serialized())],
             usage: TokenUsage(input: 3_930, output: 60, cacheRead: 2_400)),
        turn([write("w9", greetProbeName, greetProbe),
              editFile("e9", "ContentView.swift", old: "ResourceProbe()", new: "ResourceProbe()\n                GreetProbe()"),
              build("b8")],
             usage: TokenUsage(input: 3_935, output: 160, cacheRead: 2_400)),
        // The agent keeps project notes: the file, the feed row and a new chat's first message must all show them.
        turn([call(notesCallID, "update_notes", JSONValue.object(["contents": .string(notesText)]).serialized())],
             usage: TokenUsage(input: 3_940, output: 40, cacheRead: 2_400)),
        // The user asked for a rename: project.json and the feed must both show it.
        turn([call("n1", "rename_app", JSONValue.object(["name": .string(renamedTo)]).serialized())],
             usage: TokenUsage(input: 3_950, output: 20, cacheRead: 2_400)),
        .turn(AgentTurn(content: [.text("Done: the counter builds.")], stopReason: .endTurn,
                        usage: TokenUsage(input: 3_700, output: 24, cacheRead: 2_400), servedModel: DemoModelID.opus)),
    ]

    private static func turn(_ content: [ContentBlock], usage: TokenUsage) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: content, stopReason: .toolUse, usage: usage, servedModel: DemoModelID.opus))
    }

    private static func write(_ id: String, _ name: String, _ contents: String) -> ContentBlock {
        let input = JSONValue.object(["name": .string(name), "contents": .string(contents)])
        return .toolUse(id: id, name: "write_file", input: input, rawInput: input.serialized())
    }

    private static func editFile(_ id: String, _ name: String, old: String, new: String) -> ContentBlock {
        let edit = JSONValue.object(["old_text": .string(old), "new_text": .string(new), "replace_all": .bool(false)])
        let input = JSONValue.object(["name": .string(name), "edits": .array([edit])])
        return .toolUse(id: id, name: AgentTools.editFileName, input: input, rawInput: input.serialized())
    }

    private static func writeAsset(_ id: String, _ name: String, _ contents: String) -> ContentBlock {
        call(id, "write_asset", JSONValue.object(["name": .string(name), "contents": .string(contents)]).serialized())
    }

    private static func download(_ id: String, _ url: String, _ name: String) -> ContentBlock {
        call(id, "download_asset", JSONValue.object(["url": .string(url), "name": .string(name)]).serialized())
    }

    private static func build(_ id: String) -> ContentBlock {
        .toolUse(id: id, name: "build", input: JSONValue.object([JSONValue.Member]()), rawInput: "{}")
    }

    private static func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
        .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
    }
}

private struct NoBuilder: AgentBuilding {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

// MARK: - Live smoke

/// Simulator scenario (`-agent-live "<prompt>" [-agent-followup "<prompt 2>"] [-agent-model <id>] [-agent-record-sse]`):
/// ONE real run against the Anthropic API with the real tools and `BuildService`, started through the normal
/// "New with Agent" path.
///
/// With `-agent-followup` the scenario instead drives one agent chat (`AgentChatSession`, as the chat sheet does):
/// request 1 on a fresh project, then, once it succeeded and handed off, the follow-up on the same thread.
/// `agent-live.json` then carries `requests` (one entry per request, with the first turn's usage, which the
/// script's cache check reads) and `followup`.
///
/// `-agent-answers you-decide` answers every question the agent asks with "You decide" and records each batch in
/// `agent-live.json` under `asks` (`round` within its request, question `count`, and whether it came before the
/// request's first file write). The run is not gated on asking; the verdict only reports it.
///
/// The key comes only from the `AGENT_API_KEY` environment variable (`simctl` passes it as
/// `SIMCTL_CHILD_AGENT_API_KEY`) into an in-memory key store: never the Keychain, never a file. The run is capped at
/// 12 turns and defaults to Haiku to limit spend. `-agent-record-sse` writes each raw response stream to
/// `Documents/agent-live/sse-<n>.sse`.
///
/// Writes `Documents/agent-live/agent-live.json`, a copy of the run's `agent.json` and `progress.jsonl`,
/// `build-log.txt`, and finally `DONE`.
@MainActor
final class AgentLiveScenario: ScriptedScenario {
    static let flag = "-agent-live"
    static let modelFlag = "-agent-model"
    static let recordFlag = "-agent-record-sse"
    static let followupFlag = "-agent-followup"
    static let answersFlag = "-agent-answers"
    static let youDecideValue = "you-decide"
    static let chatProjectName = "Agent Live Chat"
    static let launchTimeout: Duration = .seconds(120)
    static let keyVariable = "AGENT_API_KEY"
    static let defaultModel = DemoModelID.anthropic(DemoModelID.haiku)
    static let caps = AgentRunner.Caps(maxTurns: 12)
    static let timeout: Duration = .seconds(900)
    static let poll: Duration = .milliseconds(500)

    struct Result: Codable {
        let prompt: String
        let model: String
        let outcome: String
        let outcomeDetail: String?
        let turns: Int
        let builds: Int
        let failedBuilds: Int
        let costUSD: Double?
        let usage: TokenUsage
        let launchCount: Int
        /// The runtime of the last launch (`stub` on the simulator).
        let launchRuntime: String?
        let recordedStreams: Int
        let runFolder: String?
        let setupError: String?
        /// Set only for a chat run (`-agent-followup`).
        let followup: String?
        let requests: [RequestResult]?
        /// One entry per question batch the agent asked (and the harness answered). Empty when it never asked.
        let asks: [AskRecord]
        /// Agent-initiated `run` calls, and final checks, that reached the app-check runner.
        var appRuns = 0
        var finalChecks = 0
    }

    struct AskRecord: Codable, Equatable {
        /// 1-based within its request.
        let round: Int
        let count: Int
        let beforeFirstWrite: Bool
    }

    /// One request of a chat run. `firstTurnUsage` is the usage of the request's first API turn.
    struct RequestResult: Codable {
        let index: Int
        let prompt: String
        let outcome: String
        let outcomeDetail: String?
        let turns: Int
        let builds: Int
        let failedBuilds: Int
        let costUSD: Double?
        let usage: TokenUsage
        let firstTurnUsage: TokenUsage?
    }

    let openProjectID: UUID? = nil
    let settings: AgentSettingsModel
    var agentDemo: AgentDemoStart? { followup == nil ? .run(prompt) : nil }

    private let prompt: String
    private let followup: String?
    private let store: ProjectStore
    private let selectedModel: AgentModel
    private let buildModel: ProjectBuildModel
    private let probe: LaunchProbe
    private let output: URL
    private let runsRoot: URL
    private let transport: any HTTPTransport
    private let startedAt = Date()
    private var didLaunch = false
    private var appRuns = 0
    private var finalChecks = 0
    private var setupError: String?
    private let answersYouDecide: Bool
    private var asks: [AskRecord] = []
    private var answeredBatches = Set<String>()
    private var attended: [AgentChatSession] = []

    static func fromLaunchArguments(_ args: [String], environment: [String: String], store: ProjectStore,
                                    documents: URL, model: ProjectBuildModel) -> AgentLiveScenario? {
        guard let prompt = value(after: flag, in: args), !prompt.isEmpty else { return nil }
        return AgentLiveScenario(prompt: prompt, followup: value(after: followupFlag, in: args),
                                 modelID: value(after: modelFlag, in: args), recordsSSE: args.contains(recordFlag),
                                 answersYouDecide: value(after: answersFlag, in: args) == youDecideValue,
                                 key: environment[keyVariable]?.trimmingCharacters(in: .whitespacesAndNewlines),
                                 store: store, documents: documents, model: model)
    }

    private static func value(after flag: String, in args: [String]) -> String? {
        args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
    }

    private init(prompt: String, followup: String?, modelID: String?, recordsSSE: Bool, answersYouDecide: Bool, key: String?,
                 store: ProjectStore, documents: URL, model: ProjectBuildModel) {
        self.prompt = prompt
        self.answersYouDecide = answersYouDecide
        self.followup = followup?.isEmpty == false ? followup : nil
        self.store = store
        buildModel = model
        probe = LaunchProbe(launcher: model.launcher)
        output = documents.appendingPathComponent("agent-live")
        runsRoot = documents.appendingPathComponent("runs")
        var problems: [String] = []
        // Any Anthropic ID: the API is the judge of which exist.
        if let modelID, modelID.isEmpty { problems.append("empty model id") }
        selectedModel = modelID.flatMap { $0.isEmpty ? nil : DemoModelID.anthropic($0) } ?? Self.defaultModel
        if key?.isEmpty ?? true { problems.append("\(Self.keyVariable) is not set") }
        let fm = FileManager.default
        try? fm.removeItem(at: output)
        do { try fm.createDirectory(at: output, withIntermediateDirectories: true) } catch { problems.append("\(error)") }
        setupError = problems.isEmpty ? nil : problems.joined(separator: "; ")
        transport = recordsSSE ? SSERecordingTransport(inner: URLSessionTransport(), folder: output) : URLSessionTransport()
        settings = AgentSettings.demo(key: key?.isEmpty == false ? key : nil, model: selectedModel)
        Task { await self.finish() }
    }

    /// The real API behind retry, the real builder, the real (final-build-only) launch, and the lowered turn cap.
    lazy var kit: AgentKit = AgentKit(
        makeBackend: { [unowned self] key, model in
            RetryingBackend(inner: ClaudeBackend(apiKey: key, model: model, transport: self.transport))
        },
        makeBuilder: { [unowned self] in AgentBuildAdapter(model: self.buildModel) },
        launch: { [unowned self] in
            await self.buildModel.launchLastBuild()
            self.didLaunch = true
        },
        runsRoot: runsRoot,
        caps: Self.caps,
        makeAppRunner: { [unowned self] builder, runFolder in
            // The real app-check runner, counted by kind: an agent-initiated `run` versus the final check.
            guard let real = AgentKit.appRunner(model: self.buildModel)(builder, runFolder) else { return nil }
            return { request in
                if request.isFinal { self.finalChecks += 1 } else { self.appRuns += 1 }
                return try await real(request)
            }
        },
        chatCreated: { [unowned self] session in self.attend(session) },
        reference: AgentKit.liveReference())

    // MARK: Answering (-agent-answers you-decide)

    /// Answers each batch the session asks with "You decide" and records it. Polls like the other waits do, so it needs
    /// no hook into the session's internals; the session is kept alive by `attended` for the run's duration.
    private func attend(_ session: AgentChatSession) {
        guard answersYouDecide else { return }
        attended.append(session)
        Task { [weak self, weak session] in
            while let self, let session {
                if let batch = session.pendingAsk { self.answer(batch, in: session) }
                try? await Task.sleep(for: Self.poll)
            }
        }
    }

    private func answer(_ batch: AgentQuestionBatch, in session: AgentChatSession) {
        guard answeredBatches.insert(batch.toolUseID).inserted else { return }
        let pending = session.chat.thread?.pendingRequest
        let wroteFiles = pending?.progress.log.contains { entry in
            switch entry.kind {
            case .fileWritten, .fileDeleted: true
            default: false
            }
        } ?? false
        // The runner counts a round before it asks, so the pending checkpoint already includes this one.
        let round = pending?.progress.askRounds ?? asks.count + 1
        asks.append(AskRecord(round: round, count: batch.questions.count, beforeFirstWrite: !wroteFiles))
        session.answer(batch.questions.map { AgentAnswer(questionID: $0.id, youDecide: true) })
    }

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    // MARK: Finishing

    private func finish() async {
        if followup != nil { await finishChat(); return }
        var found: (record: AgentRunRecord, folder: URL)?
        if setupError == nil {
            let deadline = ContinuousClock.now + Self.timeout
            while found == nil, ContinuousClock.now < deadline {
                found = latestAgentRecord(runsRoot: runsRoot, prompt: prompt, since: startedAt)
                if found == nil { try? await Task.sleep(for: Self.poll) }
            }
            while found?.record.outcome == "succeeded", !didLaunch, ContinuousClock.now < deadline {
                try? await Task.sleep(for: Self.poll)
            }
        }
        write(found)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }

    // MARK: Chat run (-agent-followup)

    /// Request 1, then (only if it succeeded and launched) the follow-up. Each launch is awaited by counting the
    /// launcher's records: the chat launches through its own builder, not through `kit.launch`.
    private func finishChat() async {
        var requests: [RequestResult] = []
        if setupError == nil {
            do {
                let project = try store.create(name: Self.chatProjectName)
                let session = kit.makeChat(project: project, store: store, settings: settings)
                for (n, text) in [prompt, followup ?? ""].enumerated() {
                    session.send(text)
                    try await wait(Self.timeout) { !session.isRunning && (session.chat.thread?.requests.count ?? 0) > n }
                    guard session.chat.thread?.requests.last?.outcome == "succeeded" else { break }
                    try await wait(Self.launchTimeout) { self.probe.launchCount > n }
                }
                requests = (session.chat.thread?.requests ?? []).map(Self.requestResult)
            } catch { setupError = "\(error)" }
        }
        writeChat(requests)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }

    private static func requestResult(_ request: AgentRequestSummary) -> RequestResult {
        var first: TokenUsage?
        var turns = 0, builds = 0, failedBuilds = 0
        for entry in request.log {
            switch entry.kind {
            case .turnUsage(_, let usage, _): first = first ?? usage; turns += 1
            case .build(let succeeded, _, _): builds += 1; if !succeeded { failedBuilds += 1 }
            default: break
            }
        }
        return RequestResult(index: request.index, prompt: request.prompt, outcome: request.outcome,
                             outcomeDetail: request.outcomeDetail, turns: turns, builds: builds,
                             failedBuilds: failedBuilds, costUSD: request.costUSD, usage: request.usage,
                             firstTurnUsage: first)
    }

    private struct Timeout: Error, CustomStringConvertible {
        var description: String { "timed out waiting for a request or its launch" }
    }

    private func wait(_ limit: Duration, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Timeout() }
            try? await Task.sleep(for: Self.poll)
        }
    }

    private func writeChat(_ requests: [RequestResult]) {
        let fm = FileManager.default
        let streams = ((try? fm.contentsOfDirectory(atPath: output.path)) ?? []).filter { $0.hasSuffix(".sse") }.count
        let costs = requests.map(\.costUSD)
        let result = Result(
            prompt: prompt, model: selectedModel.id, outcome: requests.last?.outcome ?? "no run record",
            outcomeDetail: requests.last?.outcomeDetail, turns: requests.map(\.turns).reduce(0, +),
            builds: requests.map(\.builds).reduce(0, +), failedBuilds: requests.map(\.failedBuilds).reduce(0, +),
            costUSD: costs.contains { $0 == nil } || costs.isEmpty ? nil : costs.compactMap { $0 }.reduce(0, +),
            usage: requests.map(\.usage).reduce(TokenUsage(), +), launchCount: probe.launchCount,
            launchRuntime: probe.runtimeName, recordedStreams: streams, runFolder: nil, setupError: setupError, followup: followup, requests: requests, asks: asks,
            appRuns: appRuns, finalChecks: finalChecks)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("agent-live.json")) }
        try? buildModel.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        // Each request's own record and progress log, numbered by request.
        let folders = ((try? fm.contentsOfDirectory(at: runsRoot, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.contains("-agent-") }
        for (n, request) in requests.enumerated() {
            guard let folder = folders.filter({ Self.record(in: $0)?.prompt == request.prompt })
                .max(by: { $0.lastPathComponent < $1.lastPathComponent }) else { continue }
            for name in [AgentRunFiles.recordName, AgentRunFiles.progressName] {
                try? fm.copyItem(at: folder.appendingPathComponent(name), to: output.appendingPathComponent("request\(n + 1)-\(name)"))
            }
        }
    }

    private static func record(in folder: URL) -> AgentRunRecord? {
        (try? Data(contentsOf: folder.appendingPathComponent(AgentRunFiles.recordName))).flatMap { try? AgentRunRecord.decode($0) }
    }

    private func write(_ found: (record: AgentRunRecord, folder: URL)?) {
        let fm = FileManager.default
        let record = found?.record
        let streams = ((try? fm.contentsOfDirectory(atPath: output.path)) ?? []).filter { $0.hasSuffix(".sse") }.count
        let result = Result(
            prompt: prompt, model: selectedModel.id, outcome: record?.outcome ?? "no run record",
            outcomeDetail: record?.outcomeDetail, turns: record?.turns ?? 0, builds: record?.builds ?? 0,
            failedBuilds: record?.failedBuilds ?? 0, costUSD: record?.estimatedCostUSD, usage: record?.usage ?? TokenUsage(),
            launchCount: probe.launchCount, launchRuntime: probe.runtimeName, recordedStreams: streams,
            runFolder: found?.folder.lastPathComponent, setupError: setupError, followup: nil, requests: nil, asks: asks,
            appRuns: appRuns, finalChecks: finalChecks)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("agent-live.json")) }
        try? buildModel.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        if let found {
            for name in [AgentRunFiles.recordName, AgentRunFiles.progressName] {
                try? fm.copyItem(at: found.folder.appendingPathComponent(name), to: output.appendingPathComponent(name))
            }
        }
    }
}

/// Tees each successful `/v1/messages` response stream to `sse-<n>.sse` (n from 1) while passing it on unchanged.
private struct SSERecordingTransport: HTTPTransport {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    }

    let inner: any HTTPTransport
    let folder: URL
    private let counter = Counter()

    init(inner: any HTTPTransport, folder: URL) { self.inner = inner; self.folder = folder }

    func send(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        let (response, stream) = try await inner.send(request)
        guard response.statusCode == 200, request.url?.path == "/v1/messages" else { return (response, stream) }
        let file = folder.appendingPathComponent("sse-\(counter.next()).sse")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try? FileHandle(forWritingTo: file)
        let tee = AsyncThrowingStream<Data, Error> { continuation in
            let pump = Task {
                do {
                    for try await chunk in stream {
                        try? handle?.write(contentsOf: chunk)
                        continuation.yield(chunk)
                    }
                    try? handle?.close()
                    continuation.finish()
                } catch {
                    try? handle?.close()
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in pump.cancel() }
        }
        return (response, tee)
    }
}
#endif
