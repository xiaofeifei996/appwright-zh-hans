import Foundation

/// Short, deterministic number formats for the agent screens (no locale: these sit next to code and logs).
public enum AgentFormat {
    public static func tokens(_ count: Int) -> String {
        if count < 1_000 { return "\(count)" }
        if count < 10_000 { return oneDecimal(Double(count) / 1_000) + "k" }
        let thousands = Int((Double(count) / 1_000).rounded())
        if thousands < 1_000 { return "\(thousands)k" }
        return oneDecimal(Double(count) / 1_000_000) + "M"
    }

    public static func bytes(_ count: Int) -> String {
        if count < 1_000 { return count == 1 ? "1 byte" : "\(count) bytes" }
        if count < 10_000 { return oneDecimal(Double(count) / 1_000) + " KB" }
        if count < 1_000_000 { return "\(Int((Double(count) / 1_000).rounded())) KB" }
        return oneDecimal(Double(count) / 1_000_000) + " MB"
    }

    /// "1.2k in · 340 out", plus "· N cached" (reads and writes) when the cache was used.
    public static func usage(_ usage: TokenUsage) -> String {
        var parts = ["\(tokens(usage.input)) in", "\(tokens(usage.output)) out"]
        let cached = usage.cacheRead + usage.cacheWrite
        if cached > 0 { parts.append("\(tokens(cached)) cached") }
        return parts.joined(separator: " · ")
    }

    public static func location(_ d: Diagnostic) -> String {
        guard let file = d.file else { return "<unknown>" }
        return "\(file):\(d.line):\(d.column)"
    }

    /// "38s", "1m 12s".
    public static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total < 60 ? "\(total)s" : "\(total / 60)m \(total % 60)s"
    }

    /// `text` with an invisible zero-width space between the characters of every token longer than `maxUnbroken`, so
    /// a long identifier or path wraps by character instead of being hyphenated at large text sizes. Nothing visible
    /// changes; use the original text for accessibility labels and copying.
    public static func breakable(_ text: String, maxUnbroken: Int = 8) -> String {
        let zeroWidthSpace = "\u{200B}"
        var result = ""
        var token = ""
        func flush() {
            result += token.count > maxUnbroken ? token.map(String.init).joined(separator: zeroWidthSpace) : token
            token = ""
        }
        for character in text {
            if character.isWhitespace { flush(); result.append(character) } else { token.append(character) }
        }
        flush()
        return result
    }

    /// "0:59", "1:02", "1:00:05": the ticking clock of a live request.
    public static func elapsed(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        let (hours, minutes, secs) = (total / 3_600, total % 3_600 / 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    public static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    /// One decimal, rounded half away from zero, without a trailing ".0".
    private static func oneDecimal(_ value: Double) -> String {
        let tenths = (value * 10).rounded(.toNearestOrAwayFromZero)
        return tenths.truncatingRemainder(dividingBy: 10) == 0 ? "\(Int(tenths / 10))" : String(format: "%.1f", tenths / 10)
    }
}

/// What a write changed, for the file card.
public struct AgentFileChange: Equatable, Sendable {
    public let added: Int
    public let removed: Int
    public let bytes: Int
    /// The first changed lines, if this process saw the write; empty for a reopened thread.
    public let hunk: [DiffLine]
    public init(added: Int, removed: Int, bytes: Int, hunk: [DiffLine] = []) {
        self.added = added; self.removed = removed; self.bytes = bytes; self.hunk = hunk
    }
}

/// A failed build's first errors, and whether a later build fixed it.
public struct AgentBuildFailure: Equatable, Sendable {
    public let errorCount: Int
    public let errors: [AgentBuildError]
    public let isFixed: Bool
    public init(errorCount: Int, errors: [AgentBuildError], isFixed: Bool) {
        self.errorCount = errorCount; self.errors = errors; self.isFixed = isFixed
    }
}

/// One scannable line of the live run log.
public struct AgentLogRow: Identifiable, Equatable, Sendable {
    public enum Tone: Equatable, Sendable { case neutral, accent, success, failure, warning, muted }

    /// The id of the log entry the row stands for, so rows keep their identity as the log grows.
    public let id: Int
    public let symbol: String
    public let tone: Tone
    public let title: String
    /// Shown in a monospaced font after the title.
    public let fileName: String?
    /// Trailing secondary text: a size, an error count, a turn's tokens.
    public let detail: String?
    /// A second line under the title (a tool error's text).
    public let message: String?
    public let isPending: Bool
    public let isTurnHeader: Bool
    /// Set for a write that recorded line counts; nil rows (older threads) draw the plain line.
    public var fileChange: AgentFileChange?
    /// Set for a failed build that recorded its errors; nil rows (older threads) draw the plain line.
    public var buildFailure: AgentBuildFailure?
    /// Set for a run whose screenshot reached the model: the feed shows its thumbnail. Nil for a blank or missing one.
    public var screenshot: ScreenshotRef?
    /// P-11: a run's steps as sub-lines ("Tapped Add"), its notes ("Hang 2.4 s") and every picture it sent.
    public var stepLines: [AgentStepSubLine] = []
    /// A message the user added mid-run: drawn like the request's own prompt, with its full text.
    public var isUserMessage = false
    public var notes: [String] = []
    public var screenshots: [ScreenshotRef] = []

    init(id: Int, symbol: String, tone: Tone, title: String, fileName: String? = nil, detail: String? = nil,
         message: String? = nil, isPending: Bool = false, isTurnHeader: Bool = false,
         fileChange: AgentFileChange? = nil, buildFailure: AgentBuildFailure? = nil, screenshot: ScreenshotRef? = nil) {
        self.fileChange = fileChange; self.buildFailure = buildFailure; self.screenshot = screenshot
        self.id = id; self.symbol = symbol; self.tone = tone; self.title = title; self.fileName = fileName
        self.detail = detail; self.message = message; self.isPending = isPending; self.isTurnHeader = isTurnHeader
    }
}

/// Turns the runner's log into rows: a tool call is folded into the entry that reports its effect, and the last
/// call shows as in progress while its tool is running.
public enum AgentLogPresentation {
    /// `hunks` are the runner's in-memory mini diffs by log entry ID.
    public static func rows(from log: [AgentLogEntry], phase: AgentRunner.Phase,
                            hunks: [Int: [DiffLine]] = [:]) -> [AgentLogRow] {
        let fixed = AgentBuildFold.resolvedFailures(in: log)
        return log.indices.compactMap { index in
            let next = log.indices.contains(index + 1) ? log[index + 1].kind : nil
            let isLast = index == log.count - 1
            var row = row(for: log[index], next: next, isRunning: isLast && isToolRunning(phase))
            if var enriched = row {
                enrich(&enriched, kind: log[index].kind, hunk: hunks[log[index].id] ?? [],
                       isFixed: fixed.contains(log[index].id))
                row = enriched
            }
            return row
        }
    }

    private static func enrich(_ row: inout AgentLogRow, kind: AgentLogEntry.Kind, hunk: [DiffLine], isFixed: Bool) {
        switch kind {
        case .fileWritten(_, let bytes, let added?, let removed?):
            row.fileChange = AgentFileChange(added: added, removed: removed, bytes: bytes, hunk: hunk)
        case .build(false, let count, let errors?) where !errors.isEmpty:
            row.buildFailure = AgentBuildFailure(errorCount: count, errors: errors, isFixed: isFixed)
        default: break
        }
    }

    private static func isToolRunning(_ phase: AgentRunner.Phase) -> Bool {
        switch phase {
        case .tool, .building: true
        default: false
        }
    }

    private static func row(for entry: AgentLogEntry, next: AgentLogEntry.Kind?, isRunning: Bool) -> AgentLogRow? {
        let id = entry.id
        switch entry.kind {
        case .toolCall(let name, let target):
            if let next, reportsEffect(next, of: name) { return nil }
            return callRow(id: id, name: name, target: target, isRunning: isRunning)
        case .fileWritten(let name, let bytes, _, _):
            return AgentLogRow(id: id, symbol: "square.and.pencil", tone: .accent, title: "Wrote", fileName: name,
                               detail: AgentFormat.bytes(bytes))
        case .fileDeleted(let name):
            return AgentLogRow(id: id, symbol: "trash", tone: .neutral, title: "Deleted", fileName: name)
        case .build(true, _, _):
            return AgentLogRow(id: id, symbol: "checkmark.circle.fill", tone: .success, title: "Build succeeded")
        case .build(false, let errors, _):
            return AgentLogRow(id: id, symbol: "xmark.circle.fill", tone: .failure, title: "Build failed",
                               detail: errors > 0 ? AgentFormat.count(errors, "error") : nil)
        case .assetWritten(let name, let bytes, _, _):
            return AgentLogRow(id: id, symbol: "doc.badge.plus", tone: .accent,
                               title: "Wrote \(name) (\(AssetSize.label(bytes)))")
        case .assetDownloaded(let name, let bytes, let host):
            return AgentLogRow(id: id, symbol: "arrow.down.circle.fill", tone: .accent,
                               title: "Downloaded \(name) (\(AssetSize.label(bytes))) from \(host)")
        case .namedApp(let name):
            return AgentLogRow(id: id, symbol: "textformat", tone: .accent, title: "Named the app \(name)")
        case .updatedNotes:
            return AgentLogRow(id: id, symbol: "note.text", tone: .accent, title: "Updated project notes")
        case .renamedApp(let name):
            return AgentLogRow(id: id, symbol: "textformat", tone: .accent, title: "Renamed to \(name)")
        case .assetDeleted(let name):
            return AgentLogRow(id: id, symbol: "trash", tone: .neutral, title: "Deleted", fileName: name)
        case .toolError(let name, let message):
            return AgentLogRow(id: id, symbol: "exclamationmark.triangle.fill", tone: .warning,
                               title: "\(label(of: name)) failed", message: message)
        case .userAdded(let text):
            var row = AgentLogRow(id: id, symbol: "person.crop.circle.fill", tone: .accent, title: "You added", message: text)
            row.isUserMessage = true
            return row
        case .askedQuestions(let count):
            return AgentLogRow(id: id, symbol: "questionmark.bubble", tone: .accent,
                               title: "Asked \(AgentFormat.count(count, "question"))")
        case .ranApp(let outcome, let ranForMs, let final, let screenshot, _, let steps, let extra, let hangMs, let peakBytes, _):
            let detail = ranForMs > 0 ? String(format: "%.1f s", Double(ranForMs) / 1000) : nil
            var shown: AgentLogRow
            if outcome == .stoppedByUser {
                shown = AgentLogRow(id: id, symbol: "hand.raised.fill", tone: .neutral, title: "You stopped the check",
                                    detail: detail)
            } else {
                shown = AgentLogRow(id: id, symbol: outcome == .running ? "play.circle.fill" : "exclamationmark.octagon.fill",
                                    tone: outcome == .running ? .success : .failure,
                                    title: (final ? "Final check: " : "Ran the app: ") + AgentLogPresentation.runLabel(outcome),
                                    detail: detail, screenshot: screenshot)
            }
            shown.stepLines = AgentStepFeed.lines(steps ?? [])
            shown.notes = AgentStepFeed.notes(hangMs: hangMs, peakBytes: peakBytes)
            shown.screenshots = Array(([screenshot].compactMap { $0 } + (extra ?? [])).prefix(AgentStepFeed.maxThumbnails))
            return shown
        case .stoppedInBackground:
            return AgentLogRow(id: id, symbol: "moon.zzz", tone: .warning, title: "Stopped in background")
        case .askedNetworkAccess(let domain):
            return AgentLogRow(id: id, symbol: "globe", tone: .accent, title: "Asked to use", fileName: domain)
        case .networkAccess(let domain, let approved):
            return AgentLogRow(id: id, symbol: approved ? "checkmark.circle" : "xmark.circle", tone: approved ? .success : .warning,
                               title: approved ? "Network access allowed" : "Network access denied", fileName: domain)
        case .pausedForNetwork:
            return AgentLogRow(id: id, symbol: "wifi.exclamationmark", tone: .warning, title: "Lost the connection while away",
                               detail: "Continued when you came back")
        case .thinkingDropped:
            return AgentLogRow(id: id, symbol: "brain", tone: .muted, title: "Earlier reasoning couldn't be reused")
        case .readDesignGuide(let topic):
            return AgentLogRow(id: id, symbol: "book", tone: .neutral,
                               title: "Read design guide: \(DesignGuideCatalog.topics.first { $0.slug == topic }?.title ?? topic)")
        case .lookedUpDocs(_, let label):
            return AgentLogRow(id: id, symbol: "doc.text.magnifyingglass", tone: .neutral,
                               title: "Looked up Apple docs: \(label)")
        case .readPage(_, let title, let host, let slice, _):
            return AgentLogRow(id: id, symbol: "globe", tone: .neutral, title: "Read \(title)", detail: "\(host) · \(slice.label)")
        case .searchedWeb(let query, let results):
            return AgentLogRow(id: id, symbol: "magnifyingglass", tone: .neutral, title: "Searched the web: “\(query)”",
                               detail: AgentFormat.count(results, "result"))
        case .viewedAttachment(let name):
            return AgentLogRow(id: id, symbol: "eye", tone: .muted, title: "Looked at \(name)")
        case .addedToApp(let attachment, let asset, _):
            return AgentLogRow(id: id, symbol: "paperclip.badge.ellipsis", tone: .accent,
                               title: "Added \(attachment) to the app" + (asset == attachment ? "" : " as \(asset)"))
        case .addedPackage(let name, let tag, let license):
            return AgentLogRow(id: id, symbol: "shippingbox", tone: .accent, title: "Added \(name) \(tag)", detail: license)
        case .removedPackage(let name):
            return AgentLogRow(id: id, symbol: "shippingbox", tone: .muted, title: "Removed \(name)")
        case .compiledPackage(let name, let index, let total, let ms):
            return AgentLogRow(id: id, symbol: "hammer", tone: .muted, title: "Compiled \(name) (\(index) of \(total))",
                               detail: String(format: "%.1f s", Double(ms) / 1000))
        case .turnUsage(let turn, let usage, let cost):
            let detail = AgentFormat.usage(usage) + (cost.map { " · " + Pricing.format($0) } ?? "")
            return AgentLogRow(id: id, symbol: "sparkle", tone: .muted, title: "Turn \(turn)", detail: detail,
                               isTurnHeader: true)
        }
    }

    private static func reportsEffect(_ kind: AgentLogEntry.Kind, of tool: String) -> Bool {
        switch kind {
        case .fileWritten: tool == "write_file" || tool == AgentTools.editFileName
        case .fileDeleted, .assetDeleted: tool == "delete_file"
        case .assetWritten: tool == "write_asset"
        case .assetDownloaded: tool == "download_asset"
        case .build: tool == "build"
        case .toolError(let name, _): name == tool
        case .toolCall, .namedApp, .turnUsage, .askedQuestions, .userAdded, .stoppedInBackground, .thinkingDropped, .pausedForNetwork,
             .askedNetworkAccess, .networkAccess: false
        case .ranApp: tool == "run"
        case .readDesignGuide: tool == "design_guide"
        case .lookedUpDocs: tool == "apple_docs"
        case .readPage: tool == "read_page"
        case .searchedWeb: tool == "web_search"
        case .viewedAttachment: tool == AgentTools.viewAttachmentName
        case .addedToApp: tool == AgentTools.addToAppName
        case .renamedApp: tool == AgentTools.renameAppName
        case .updatedNotes: tool == AgentTools.updateNotesName
        case .addedPackage: tool == AgentTools.addPackageName
        case .removedPackage: tool == AgentTools.removePackageName
        case .compiledPackage: false
        }
    }

    private static func callRow(id: Int, name: String, target: String?, isRunning: Bool) -> AgentLogRow {
        let (symbol, running, done): (String, String, String) = switch name {
        case "list_files": ("list.bullet", "Listing files", "Listed files")
        case AgentTools.grepFilesName: ("magnifyingglass", "Searching for", "Search for")
        case "read_file": ("doc.text.magnifyingglass", "Reading", "Read")
        case "write_file": ("square.and.pencil", "Writing", "Write")
        case AgentTools.editFileName: ("pencil.line", "Editing", "Edit")
        case "delete_file": ("trash", "Deleting", "Delete")
        case "build": ("hammer", "Building", "Build")
        case "run": ("play.circle", "Running the app", "Run")
        case "design_guide": ("book", "Reading the design guide", "Read design guide")
        case "apple_docs": ("doc.text.magnifyingglass", "Looking up Apple docs", "Look up Apple docs")
        case "write_asset": ("doc.badge.plus", "Writing", "Write")
        case "download_asset": ("arrow.down.circle", "Downloading", "Download")
        case "read_page": ("globe", "Reading", "Read")
        case "web_search": ("magnifyingglass", "Searching the web", "Search the web")
        case "view_attachment": ("eye", "Looking at", "Look at")
        case "add_to_app": ("paperclip.badge.ellipsis", "Adding to the app", "Add to the app")
        case "rename_app": ("textformat", "Renaming the app", "Rename the app")
        case AgentTools.setBuildSettingName: ("slider.horizontal.3", "Changing a build setting", "Change a build setting")
        case AgentTools.updateNotesName: ("note.text", "Updating project notes", "Update project notes")
        case "add_package": ("shippingbox", "Adding", "Add")
        case "remove_package": ("shippingbox", "Removing", "Remove")
        default: ("wrench.and.screwdriver", name, name)
        }
        return AgentLogRow(id: id, symbol: symbol, tone: .neutral, title: isRunning ? running : done,
                           fileName: target, isPending: isRunning)
    }

    static func runLabel(_ outcome: AgentAppRunOutcome) -> String {
        switch outcome {
        case .running: "healthy"
        case .crashed: "crashed"
        case .launchFailed: "didn't launch"
        case .stoppedByUser: "stopped"
        case .unavailable: "not available"
        }
    }

    static func label(of tool: String) -> String {
        switch tool {
        case "list_files": "List files"
        case AgentTools.grepFilesName: "Search files"
        case "read_file": "Read file"
        case "write_file": "Write file"
        case AgentTools.editFileName: "Edit file"
        case "delete_file": "Delete file"
        case "build": "Build"
        case "run": "Run the app"
        case "design_guide": "Read design guide"
        case "apple_docs": "Look up Apple docs"
        case "write_asset": "Write asset"
        case "download_asset": "Download asset"
        case "read_page": "Read page"
        case "web_search": "Search the web"
        case "view_attachment": "View attachment"
        case "add_to_app": "Add to app"
        case "rename_app": "Rename the app"
        case AgentTools.setBuildSettingName: "Change a build setting"
        case AgentTools.updateNotesName: "Update project notes"
        case "add_package": "Add package"
        case "remove_package": "Remove package"
        default: tool
        }
    }
}
