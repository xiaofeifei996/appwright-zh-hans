import EditRunKit
import Foundation

/// A `-ui-demo agent-chat-*` scene: open the project with the chat sheet, optionally at the large detent, and
/// optionally send a follow-up (replayed from a `ScriptedBackend`, never the network).
struct AgentChatDemo {
    let prompt: String?
    var large = false
    /// The thread was seeded with a request paused on two questions: open the sheet with an answer chosen for the
    /// first and "You decide" for the second.
    var presetsAnswers = false
    /// Messages the demo adds to the running request, once its runner has started turn `steersFromTurn`.
    var steers: [String] = []
    var steersFromTurn = 1

    static let followUp = "Add a refresh button that reshuffles the forecast"
    static let queuedSteers = ["Use the system refresh icon, not text", "And keep the card's corner radius"]
    static let deliveredSteers = ["Use the system refresh icon, not text"]

    /// Seeds `agent/thread.json` for the Weather Card project so the sheet has a history to show.
    /// `requests` earlier requests; `contextTokens` drives the long-chat banner. `corrupt` writes a damaged file.
    @MainActor
    static func seedThread(store: ProjectStore, projectID: UUID, requests: Int, contextTokens: Int,
                           corrupt: Bool = false, includingAssets: Bool = false, includingWeb: Bool = false,
                           includingScreenshots: Bool = false, costs: [Double?]? = nil, now: Date = Date()) {
        let url = AgentChat.threadURL(store: store, projectID: projectID)
        if corrupt {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("{\"schema\": 1, \"model\": ".utf8).write(to: url)
            return
        }
        let seeds = Array(history.prefix(requests)) + (includingAssets ? [assetsSeed] : []) + (includingWeb ? [webSeed] : [])
            + (includingScreenshots ? [screenshotsSeed] : [])
        var thread = AgentThread.new(model: DemoModelID.sonnet)
        for (index, seed) in seeds.enumerated() {
            thread = thread.appendingUserText(seed.prompt)
            let first = thread.messages.count - 1
            thread.messages.append(AgentMessage(role: .assistant, content: [.text("Done.")]))
            let startedAt = now.addingTimeInterval(Double(index - seeds.count) * 900)
            thread.requests.append(AgentRequestSummary(
                index: index, prompt: seed.prompt, firstMessageIndex: first, outcome: seed.outcome,
                outcomeDetail: nil, usage: TokenUsage(input: 6_200, output: 3_100, cacheRead: 18_400),
                costUSD: costs.map { $0.indices.contains(index) ? $0[index] : nil } ?? seed.cost, filesChanged: seed.files, log: seed.log, startedAt: startedAt,
                wallTimeSeconds: seed.seconds))
        }
        thread.contextTokens = contextTokens
        try? AgentChat.write(thread, to: url)
    }

    /// Four earlier chats in the project's history (real archive folders, written through `AgentChatArchive`) and a
    /// current chat with two requests, with mixed titles: model-style, a prompt's first line, and none.
    @MainActor
    static func seedChatList(store: ProjectStore, projectID: UUID, now: Date = Date()) {
        let archive = AgentChatArchive(store: store, projectID: projectID)
        let hour: TimeInterval = 3_600
        let earlier: [(title: String?, source: TitleSource?, requests: Int, age: TimeInterval)] = [
            ("Dark Mode Toggle", .model, 2, 3 * hour),
            ("Add a refresh button that reshuffles", .prompt, 1, 26 * hour),
            (nil, nil, 1, 3 * 24 * hour),
            ("Sunset Gradient Background", .model, 2, 15 * 24 * hour),
        ]
        for chat in earlier {
            seedThread(store: store, projectID: projectID, requests: chat.requests, contextTokens: 18_000, now: now)
            let meta = AgentChatMeta(id: UUID(), title: chat.title, titleSource: chat.source,
                                     createdAt: now.addingTimeInterval(-chat.age - hour), updatedAt: now.addingTimeInterval(-chat.age),
                                     requestCount: chat.requests)
            try? archive.archiveActive(meta: meta)
        }
        seedThread(store: store, projectID: projectID, requests: 2, contextTokens: 31_200, now: now)
        try? archive.writeActiveMeta(AgentChatMeta(
            id: UUID(), title: "Forecast Row and Units", titleSource: .model,
            createdAt: now.addingTimeInterval(-2 * hour), updatedAt: now.addingTimeInterval(-600), requestCount: 2))
    }

    static let askPrompt = "Add a weekly summary screen"
    static let askQuestions = [
        AgentQuestion(id: "q1", question: "How should the summary look?",
                      options: ["A compact list", "A bar chart", "Just the highlights",
                                "Build the full dashboard anyway (URLSession, Charts, a cached week-by-week history and pull to refresh)"],
                      allowText: false),
        AgentQuestion(id: "q2", question: "Anything it must include?",
                      options: ["Rain chances", "Wind"], allowText: true),
    ]

    static let interruptedPrompt = "A beautifully designed finger painting app with multiple tools and the ability to save and open drawings."

    /// The shape the s14 device left behind: a first request killed after an ask_user round (answered) and a round of
    /// design guide and file reads: messages, no request summary, no pending record, no meta.
    @MainActor
    static func seedInterrupted(store: ProjectStore, projectID: UUID) {
        let url = AgentChat.threadURL(store: store, projectID: projectID)
        func use(_ id: String, _ name: String, _ json: String) -> ContentBlock {
            .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
        }
        let files = (try? store.load(projectID).fileOrder) ?? []
        let seed = interruptedPrompt + "\n\nThe project currently contains these files:\n" + files.map { "- \($0)" }.joined(separator: "\n")
        var thread = AgentThread.new(model: DemoModelID.sonnet)
        thread.messages = [
            AgentMessage(role: .user, content: [.text(seed)]),
            AgentMessage(role: .assistant, content: [use("ask1", AskUser.name, #"{"questions":[{"id":"q1","question":"Which tools?","options":["Brush","Full set"]}]}"#)]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "ask1", text: #"{"answers":[{"id":"q1","choice":"Full set"}]}"#, isError: false)]),
            AgentMessage(role: .assistant, content: [use("g1", "design_guide", #"{"topic":"overview"}"#),
                                                     use("g2", "design_guide", #"{"topic":"controls"}"#),
                                                     use("r1", "read_file", #"{"name":"App.swift"}"#)]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "g1", text: "# Overview", isError: false),
                                                .toolResult(toolUseID: "g2", text: "# Controls", isError: false),
                                                .toolResult(toolUseID: "r1", text: "import SwiftUI", isError: false)]),
        ]
        thread.nextSnapshot = 1
        try? AgentChat.write(thread, to: url)
    }

    static let answerPrompt = "What's missing from the weather card?"
    static let answerReply = """
    ## Missing features

    The card shows today's forecast well, but a few things would make it feel finished:

    - **Dark mode:** the background stays light in a dark room
    - A *refresh* button, so the forecast can be reloaded
    1. Units in `Settings` (°F or °C)
    2. A seven-day outlook

    Want me to add any of these?
    """
    static let builtPrompt = "Make the high temperature stand out"
    static let builtReply = "The high temperature is now bold and larger, and the card still fits small phones."

    /// One finished request with a reply: an answered question (Markdown, no files) or a build with its summary.
    @MainActor
    static func seedReply(store: ProjectStore, projectID: UUID, answered: Bool, now: Date = Date()) {
        let prompt = answered ? answerPrompt : builtPrompt
        let reply = answered ? answerReply : builtReply
        var thread = AgentThread.new(model: DemoModelID.sonnet).appendingUserText(prompt)
        thread.messages.append(AgentMessage(role: .assistant, content: [.text(reply)]))
        let usage = TokenUsage(input: 2_400, output: 420, cacheRead: 9_860)
        let kinds: [AgentLogEntry.Kind] = answered
            ? [.turnUsage(turn: 1, usage: usage, costUSD: 0.02)]
            : [.turnUsage(turn: 1, usage: usage, costUSD: 0.02), .fileWritten(name: "ContentView.swift", bytes: 1_240, linesAdded: 6, linesRemoved: 2),
               .build(succeeded: true, errorCount: 0, errors: nil), .turnUsage(turn: 2, usage: usage, costUSD: 0.02)]
        thread.requests.append(AgentRequestSummary(
            index: 0, prompt: prompt, firstMessageIndex: 0, outcome: answered ? "answered" : "succeeded", outcomeDetail: nil,
            usage: usage, costUSD: 0.04, filesChanged: answered ? [] : ["ContentView.swift"],
            log: kinds.enumerated().map { AgentLogEntry(id: $0, kind: $1) }, startedAt: now.addingTimeInterval(-120), wallTimeSeconds: 21))
        thread.contextTokens = 12_680
        thread.nextSnapshot = 1
        try? AgentChat.write(thread, to: AgentChat.threadURL(store: store, projectID: projectID))
    }

    static let failedPrompt = "Bold the high temp"

    /// One request that did a turn of work and then failed on an API error, as a relaunch finds it: the card offers Retry.
    @MainActor
    static func seedFailedRequest(store: ProjectStore, projectID: UUID, now: Date = Date()) {
        let url = AgentChat.threadURL(store: store, projectID: projectID)
        let input = JSONValue.object(["name": .string("ContentView.swift"), "contents": .string("// bold high")])
        var thread = AgentThread.new(model: DemoModelID.sonnet).appendingUserText(failedPrompt)
        thread.messages.append(AgentMessage(role: .assistant, content: [
            .toolUse(id: "w1", name: "write_file", input: input, rawInput: input.serialized())]))
        thread.messages.append(AgentMessage(role: .user, content: [.toolResult(toolUseID: "w1", text: "Wrote ContentView.swift", isError: false)]))
        let usage = TokenUsage(input: 2_400, output: 300, cacheRead: 9_860)
        let kinds: [AgentLogEntry.Kind] = [.turnUsage(turn: 1, usage: usage, costUSD: 0.02), .toolCall(name: "write_file", target: "ContentView.swift")]
        let log = kinds.enumerated().map { AgentLogEntry(id: $0, kind: $1) }
        let detail = #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#
        let startedAt = now.addingTimeInterval(-120)
        thread.requests.append(AgentRequestSummary(
            index: 0, prompt: failedPrompt, firstMessageIndex: 0, outcome: "api_error", outcomeDetail: detail, usage: usage,
            costUSD: 0.02, filesChanged: [], log: log, startedAt: startedAt, wallTimeSeconds: 14))
        thread.failedRequest = AgentFailedRequest(
            index: 0, prompt: failedPrompt, firstMessageIndex: 0, startedAt: startedAt,
            progress: AgentRunner.Progress(turns: 1, usage: usage, knownCostUSD: 0.02, servedModels: [DemoModelID.sonnet],
                                           log: log, wallTimeSeconds: 14))
        thread.contextTokens = 12_260
        thread.nextSnapshot = 1
        try? AgentChat.write(thread, to: url)
    }

    /// Adds a request paused on `askQuestions` to the seeded thread, as a relaunch mid-ask would find it.
    @MainActor
    static func seedAsk(store: ProjectStore, projectID: UUID, now: Date = Date()) {
        let url = AgentChat.threadURL(store: store, projectID: projectID)
        guard var thread = try? AgentThreadCodec.decode(AgentThreadCodec.read(from: url)) else { return }
        thread = thread.appendingUserText(askPrompt)
        let first = thread.messages.count - 1
        let items = askQuestions.map { q in
            JSONValue.object(["id": .string(q.id), "question": .string(q.question),
                              "options": .array(q.options.map { .string($0) }), "allow_text": .bool(q.allowText)])
        }
        let input = JSONValue.object(["questions": .array(items)])
        thread.messages.append(AgentMessage(role: .assistant, content: [
            .toolUse(id: "ask-demo", name: AskUser.name, input: input, rawInput: input.serialized())]))
        let log = entries([usage(1), .toolCall(name: "read_file", target: "ContentView.swift"), usage(2),
                           .askedQuestions(count: askQuestions.count)])
        thread.pendingRequest = AgentPendingRequest(
            index: thread.requests.count, prompt: askPrompt, firstMessageIndex: first,
            startedAt: now.addingTimeInterval(-60),
            progress: .init(turns: 2, askRounds: 1, usage: TokenUsage(input: 4_200, output: 800), knownCostUSD: 0.03,
                            servedModels: [DemoModelID.sonnet], log: log, wallTimeSeconds: 9))
        try? AgentChat.write(thread, to: url)
    }

    static let networkAskPrompt = "Build a comic reader for my Komga server"
    static let networkAskDomain = "komga.local:25600"
    static let approvedDomains = ["komga.local:25600", "api.open-meteo.com", "192.168.1.20"]

    /// Adds a request waiting on a `request_network_access` approval, as a relaunch mid-approval would find it.
    @MainActor
    static func seedNetworkAsk(store: ProjectStore, projectID: UUID, now: Date = Date()) {
        let url = AgentChat.threadURL(store: store, projectID: projectID)
        guard var thread = try? AgentThreadCodec.decode(AgentThreadCodec.read(from: url)) else { return }
        thread = thread.appendingUserText(networkAskPrompt)
        let first = thread.messages.count - 1
        let input = JSONValue.object(["domain": .string(networkAskDomain),
                                      "reason": .string("Read your comic library and download pages.")])
        thread.messages.append(AgentMessage(role: .assistant, content: [
            .toolUse(id: "net-demo", name: RequestNetworkAccess.name, input: input, rawInput: input.serialized())]))
        let log = entries([usage(1), .toolCall(name: "read_file", target: "ContentView.swift"), usage(2),
                           .askedNetworkAccess(domain: networkAskDomain)])
        thread.pendingRequest = AgentPendingRequest(
            index: thread.requests.count, prompt: networkAskPrompt, firstMessageIndex: first,
            startedAt: now.addingTimeInterval(-60),
            progress: .init(turns: 2, usage: TokenUsage(input: 4_200, output: 800), knownCostUSD: 0.03,
                            servedModels: [DemoModelID.sonnet], log: log, wallTimeSeconds: 9))
        try? AgentChat.write(thread, to: url)
    }

    /// The first question answered with a chip, the second left to the agent.
    static func exampleDraft() -> AgentAnswerDraft {
        var draft = AgentAnswerDraft(questions: askQuestions)
        draft.select(option: "A compact list", for: "q1")
        draft.setYouDecide(true, for: "q2")
        return draft
    }

    private struct Seed {
        let prompt: String
        let outcome: String
        let files: [String]
        let cost: Double
        let seconds: Double
        let log: [AgentLogEntry]
    }

    private static let history = [
        Seed(prompt: "Add a five-day forecast row with weather icons", outcome: "succeeded",
             files: ["ContentView.swift"], cost: 0.06, seconds: 41,
             log: entries([usage(1), .toolCall(name: "read_file", target: "ContentView.swift"),
                           usage(2), .toolCall(name: "write_file", target: "ContentView.swift"),
                           .fileWritten(name: "ContentView.swift", bytes: 1_184),
                           .toolCall(name: "build", target: nil), .build(succeeded: true, errorCount: 0),
                           usage(3)])),
        Seed(prompt: "Let me switch between Celsius and Fahrenheit", outcome: "succeeded",
             files: ["ContentView.swift", "Temperature.swift"], cost: 0.09, seconds: 64,
             log: entries([usage(1), .toolCall(name: "write_file", target: "Temperature.swift"),
                           .fileWritten(name: "Temperature.swift", bytes: 412),
                           .toolCall(name: "write_file", target: "ContentView.swift"),
                           .fileWritten(name: "ContentView.swift", bytes: 1_260),
                           .toolCall(name: "build", target: nil), .build(succeeded: false, errorCount: 1),
                           usage(2), .toolCall(name: "write_file", target: "ContentView.swift"),
                           .fileWritten(name: "ContentView.swift", bytes: 1_271),
                           .toolCall(name: "build", target: nil), .build(succeeded: true, errorCount: 0),
                           usage(3)])),
    ]

    /// A request that wrote a data file, downloaded a picture and built: the log rows the Assets feature adds.
    private static let assetsSeed = Seed(
        prompt: "Make a flashcard app with a photo on the first card", outcome: "succeeded",
        files: ["ContentView.swift", "Deck.swift"], cost: 0.11, seconds: 72,
        log: entries([usage(1), .toolCall(name: "write_asset", target: "data.json"),
                      .assetWritten(name: "data.json", bytes: 4_096),
                      .toolCall(name: "download_asset", target: "photo.png"),
                      .assetDownloaded(name: "photo.png", bytes: 1_258_291, host: "upload.wikimedia.org"),
                      .toolCall(name: "download_asset", target: "cover.jpg"),
                      .toolError(name: "download_asset", message: "Download blocked: printer.local resolves to a private address."),
                      usage(2), .toolCall(name: "grep_files", target: "Card"), .toolCall(name: "write_file", target: "Deck.swift"),
                      .fileWritten(name: "Deck.swift", bytes: 912),
                      .toolCall(name: "build", target: nil), .build(succeeded: true, errorCount: 0),
                      .toolCall(name: "rename_app", target: nil), .renamedApp(name: "Flashcards"),
                      .toolCall(name: "update_notes", target: nil), .updatedNotes, usage(3)]))

    /// The two screenshots `UIDemo.seedScreenshots` stores: one the agent saw, and one that came back blank.
    static let demoScreenshot = ScreenshotRef(run: "app-run-1", file: "demo-agent-feed/app-run-1/shot.jpg", bytes: 18_000,
                                              width: 393, height: 852, screen: "Screen (393×852 pt):\nText \"Flashcards\" 16,59,361,41")

    /// A request that ran the app twice with a screenshot: the first showed the app, the second came back blank.
    private static let screenshotsSeed = Seed(
        prompt: "Make the flashcard deck easier to read", outcome: "succeeded",
        files: ["ContentView.swift"], cost: 0.09, seconds: 64,
        log: entries([usage(1), .toolCall(name: "write_file", target: "ContentView.swift"),
                      .fileWritten(name: "ContentView.swift", bytes: 1_204),
                      .toolCall(name: "build", target: nil), .build(succeeded: true, errorCount: 0),
                      usage(2), .toolCall(name: "run", target: nil),
                      .ranApp(outcome: .running, ranForMs: 5_000, final: false, screenshot: demoScreenshot,
                              shot: ScreenshotRecord(runId: "app-run-1", bytes: 18_000, blank: false)),
                      .toolCall(name: "run", target: nil),
                      .ranApp(outcome: .running, ranForMs: 5_000, final: false, screenshot: nil,
                              shot: ScreenshotRecord(runId: "app-run-2", bytes: 900, blank: true)),
                      usage(3)]))

    /// A request that searched the web, read a page's outline and one section, and had a read refused.
    private static let webSeed = Seed(
        prompt: "Show today's tides for Lisbon from a real source", outcome: "succeeded",
        files: ["ContentView.swift", "Tides.swift"], cost: 0.14, seconds: 58,
        log: entries([usage(1), .toolCall(name: "web_search", target: "lisbon tide times api"),
                      .searchedWeb(query: "lisbon tide times api", results: 5),
                      .toolCall(name: "read_page", target: "https://tides.example.org/lisbon"),
                      .readPage(url: "https://tides.example.org/lisbon", title: "Lisbon tide times", host: "tides.example.org",
                                slice: .outline, bytes: 8_192),
                      .toolCall(name: "read_page", target: "https://tides.example.org/lisbon"),
                      .readPage(url: "https://tides.example.org/lisbon", title: "Lisbon tide times", host: "tides.example.org",
                                slice: .section(3), bytes: 3_410),
                      .toolCall(name: "read_page", target: "https://intranet.local/tides"),
                      .toolError(name: "read_page", message: "Couldn't read the page: intranet.local resolves to a private address."),
                      usage(2), .toolCall(name: "write_file", target: "Tides.swift"),
                      .fileWritten(name: "Tides.swift", bytes: 1_020),
                      .toolCall(name: "build", target: nil), .build(succeeded: true, errorCount: 0), usage(3)]))

    private static func usage(_ turn: Int) -> AgentLogEntry.Kind {
        .turnUsage(turn: turn, usage: TokenUsage(input: 1_400 * turn, output: 900, cacheRead: 9_860), costUSD: 0.02)
    }

    private static func entries(_ kinds: [AgentLogEntry.Kind]) -> [AgentLogEntry] {
        kinds.enumerated().map { AgentLogEntry(id: $0, kind: $1) }
    }
}
