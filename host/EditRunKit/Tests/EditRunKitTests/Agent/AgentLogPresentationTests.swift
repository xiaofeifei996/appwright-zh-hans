import Testing
import Foundation
@testable import EditRunKit

private func entries(_ kinds: AgentLogEntry.Kind...) -> [AgentLogEntry] {
    kinds.enumerated().map { AgentLogEntry(id: $0.offset, kind: $0.element) }
}

@Suite struct AgentFormatTests {
    @Test(arguments: [(0, "0"), (999, "999"), (1_000, "1k"), (8_000, "8k"), (1_249, "1.2k"), (12_400, "12k"),
                      (999_499, "999k"), (1_250_000, "1.3M")])
    func tokensAreCompact(count: Int, expected: String) {
        #expect(AgentFormat.tokens(count) == expected)
    }

    @Test(arguments: [(0, "0 bytes"), (1, "1 byte"), (812, "812 bytes"), (1_250, "1.3 KB"), (12_400, "12 KB"),
                      (2_500_000, "2.5 MB")])
    func bytesAreReadable(count: Int, expected: String) {
        #expect(AgentFormat.bytes(count) == expected)
    }

    @Test func usageListsCachedTokensOnlyWhenThereAreSome() {
        #expect(AgentFormat.usage(TokenUsage(input: 1_200, output: 340)) == "1.2k in · 340 out")
        #expect(AgentFormat.usage(TokenUsage(input: 1_200, output: 340, cacheRead: 8_000, cacheWrite: 100))
            == "1.2k in · 340 out · 8.1k cached")
    }

    @Test(arguments: [(0.0, "0:00"), (59.4, "0:59"), (59.6, "1:00"), (62.0, "1:02"), (600.0, "10:00"),
                      (3_605.0, "1:00:05"), (-3.0, "0:00")])
    func elapsedTimeTicksAsMinutesAndSeconds(seconds: Double, expected: String) {
        #expect(AgentFormat.elapsed(seconds) == expected)
    }

    @Test func breakableTextOnlyAddsInvisibleBreakPointsInsideLongTokens() {
        let zwsp = "\u{200B}"
        let text = "cannot find 'forecastRows' in scope; did you mean 'ForecastRow'? ContentView.swift:48:21"
        let broken = AgentFormat.breakable(text, maxUnbroken: 8)
        #expect(broken.replacingOccurrences(of: zwsp, with: "") == text, "no visible character changes")
        #expect(broken.contains("forecast\(zwsp)R") || broken.contains("f\(zwsp)o"), "a long token can wrap anywhere")
        #expect(AgentFormat.breakable("in scope did you", maxUnbroken: 8) == "in scope did you", "short words stay whole")
        #expect(!broken.hasPrefix(zwsp) && !broken.hasSuffix(zwsp))
    }

    @Test func diagnosticLocationPrintsUnknownForANilFile() {
        let d = Diagnostic(file: nil, line: 0, column: 0, severity: .error, message: "x")
        #expect(AgentFormat.location(d) == "<unknown>")
        let e = Diagnostic(file: "A.swift", line: 4, column: 9, severity: .error, message: "x")
        #expect(AgentFormat.location(e) == "A.swift:4:9")
    }
}

@Suite struct AgentLogPresentationTests {
    @Test func aUserAddedEntryShowsAYouRowWithTheirText() {
        let rows = AgentLogPresentation.rows(from: entries(.userAdded(text: "make it blue")), phase: .idle)
        #expect(rows.map(\.title) == ["You added"])
        #expect(rows[0].message == "make it blue")
        #expect(rows[0].symbol == "person.crop.circle.fill", "the same person icon as the request's own prompt row")
        #expect(rows[0].isUserMessage)
        #expect(!AgentLogPresentation.rows(from: entries(.updatedNotes), phase: .idle)[0].isUserMessage)
        #expect(AgentProgressLine.event(.userAdded(text: "make it blue")) == "user added: “make it blue”")
        let long = String(repeating: "x", count: 100)
        #expect(AgentProgressLine.event(.userAdded(text: long)) == "user added: “\(String(repeating: "x", count: 60))…”")
    }

    @Test func askedQuestionsShowACountRowAndTheRunStatusSaysItIsWaiting() {
        let rows = AgentLogPresentation.rows(from: entries(.askedQuestions(count: 2)), phase: .idle)
        #expect(rows.map(\.title) == ["Asked 2 questions"])
        #expect(rows[0].symbol == "questionmark.bubble")
        #expect(rows[0].tone == .accent)
        let one = AgentLogPresentation.rows(from: entries(.askedQuestions(count: 1)), phase: .idle)
        #expect(one.map(\.title) == ["Asked 1 question"])
        let batch = AgentQuestionBatch(toolUseID: "a", questions: [])
        #expect(AgentRunHeader.status(.asking(batch)) == "Waiting for your answers")
    }

    @Test func stoppedInBackgroundShowsAMoonRowAndTheRunStatusSaysItIsWaitingForTheUser() {
        let rows = AgentLogPresentation.rows(from: entries(.stoppedInBackground), phase: .idle)
        #expect(rows.map(\.title) == ["Stopped in background"])
        #expect(rows[0].symbol == "moon.zzz" && rows[0].tone == .warning)
        #expect(AgentRunHeader.status(.paused(.run)) == "Waiting for you to come back")
    }

    @Test func aSearchShowsItsPatternOnAMagnifierRow() {
        let rows = AgentLogPresentation.rows(from: entries(.toolCall(name: "grep_files", target: "Counter")), phase: .thinking(turn: 2))
        #expect(rows.map(\.title) == ["Search for"])
        #expect(rows[0].fileName == "Counter" && rows[0].symbol == "magnifyingglass")
        #expect(AgentRunHeader.status(.tool(name: "grep_files")) == "Searching files")
    }

    @Test func readingTheDesignGuideShowsTheCatalogTitleAndFoldsItsCall() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "design_guide", target: "layout-spacing"), .readDesignGuide(topic: "layout-spacing")),
            phase: .thinking(turn: 2))
        #expect(rows.map(\.title) == ["Read design guide: Layout & spacing"])
        #expect(rows[0].symbol == "book")
    }

    @Test func aDocsLookupShowsTheFetchedLabelAndFoldsItsCall() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "apple_docs", target: "documentation/swiftui/button"),
                          .lookedUpDocs(path: "documentation/swiftui/button", label: "SwiftUI › Button")),
            phase: .thinking(turn: 2))
        #expect(rows.map(\.title) == ["Looked up Apple docs: SwiftUI › Button"])
        #expect(rows[0].symbol == "doc.text.magnifyingglass")
    }

    @Test func aPendingDocsLookupNamesThePathAndAFailedOneShowsItsError() {
        let pending = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "apple_docs", target: "documentation/swiftui/button")), phase: .tool(name: "apple_docs"))
        #expect(pending.map(\.title) == ["Looking up Apple docs"])
        #expect(pending[0].fileName == "documentation/swiftui/button")
        #expect(pending[0].isPending)
        let failed = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "apple_docs", target: "documentation/swiftui/x"),
                          .toolError(name: "apple_docs", message: "Couldn't load (404)")), phase: .idle)
        #expect(failed.map(\.title) == ["Look up Apple docs failed"])
    }

    @Test func guidanceRowsDoNotCountInTheDigest() {
        let log = entries(.readDesignGuide(topic: "overview"), .lookedUpDocs(path: "documentation/swiftui", label: "SwiftUI"))
        let digest = AgentRequestDigest(log: log, wallTimeSeconds: 5, costUSD: nil, filesChanged: [])
        #expect(digest.stats == "0 turns · 0 builds · 5s")
    }

    @Test func aWriteShowsOneRowWithTheFileNameAndSize() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "write_file", target: "ContentView.swift"),
                          .fileWritten(name: "ContentView.swift", bytes: 1_250)), phase: .thinking(turn: 2))
        #expect(rows.count == 1)
        #expect(rows[0].title == "Wrote")
        #expect(rows[0].fileName == "ContentView.swift")
        #expect(rows[0].detail == "1.3 KB")
        #expect(rows[0].tone == .accent)
    }

    @Test func anAssetWriteShowsOneRowWithTheFileNameAndSize() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "write_asset", target: "data.json"), .assetWritten(name: "data.json", bytes: 4_096)),
            phase: .idle)
        #expect(rows.map(\.title) == ["Wrote data.json (4 KB)"])
        #expect(rows[0].tone == .accent)
    }

    @Test func aDownloadShowsTheFileSizeAndHost() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "download_asset", target: "photo.jpg"),
                          .assetDownloaded(name: "photo.jpg", bytes: 1_258_291, host: "upload.wikimedia.org")), phase: .idle)
        #expect(rows.map(\.title) == ["Downloaded photo.jpg (1.2 MB) from upload.wikimedia.org"])
    }

    @Test func addingAnAttachmentToTheAppShowsOneAccentRow() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "add_to_app", target: "data.json"),
                          .addedToApp(attachment: "data.json", asset: "data.json", bytes: 2_048)), phase: .idle)
        #expect(rows.map(\.title) == ["Added data.json to the app"])
        #expect(rows[0].tone == .accent)
    }

    @Test func aRenamedCopyNamesTheAssetToo() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "add_to_app", target: "IMG_1.png"),
                          .addedToApp(attachment: "IMG_1.png", asset: "logo.png", bytes: 10)), phase: .idle)
        #expect(rows.map(\.title) == ["Added IMG_1.png to the app as logo.png"])
    }

    @Test func lookingAtAnAttachmentIsAQuietRow() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "view_attachment", target: "IMG_0001.heic"),
                          .viewedAttachment(name: "IMG_0001.heic")), phase: .idle)
        #expect(rows.map(\.title) == ["Looked at IMG_0001.heic"])
        #expect(rows[0].tone == .muted)
    }

    @Test func aFailedAttachmentCallNamesTheTool() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "add_to_app", target: "x.png"),
                          .toolError(name: "add_to_app", message: "No attachment named x.png.")), phase: .idle)
        #expect(rows.map(\.title) == ["Add to app failed"])
    }

    @Test func theRunFilesEventsDescribeAttachmentActions() {
        #expect(AgentProgressLine.event(.viewedAttachment(name: "a.png")) == "viewed attachment a.png")
        #expect(AgentProgressLine.event(.addedToApp(attachment: "a.png", asset: "b.png", bytes: 1)) == "added a.png to the app as b.png (1 byte)")
    }

    @Test func aDeletedAssetShowsADeleteRowAndAFailedDownloadShowsItsError() {
        let deleted = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "delete_file", target: "a.png"), .assetDeleted(name: "a.png")), phase: .idle)
        #expect(deleted.map(\.title) == ["Deleted"] && deleted[0].fileName == "a.png")
        let failed = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "download_asset", target: "a.png"),
                          .toolError(name: "download_asset", message: "Download blocked")), phase: .idle)
        #expect(failed.map(\.title) == ["Download asset failed"] && failed[0].message == "Download blocked")
        let pending = AgentLogPresentation.rows(from: entries(.toolCall(name: "download_asset", target: "a.png")),
                                                phase: .tool(name: "download_asset"))
        #expect(pending.map(\.title) == ["Downloading"] && pending[0].isPending)
    }

    @Test func buildResultsShowSuccessOrTheErrorCount() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "build"), .build(succeeded: false, errorCount: 2),
                          .toolCall(name: "build"), .build(succeeded: false, errorCount: 1),
                          .toolCall(name: "build"), .build(succeeded: true, errorCount: 0)), phase: .idle)
        #expect(rows.map(\.title) == ["Build failed", "Build failed", "Build succeeded"])
        #expect(rows.map(\.detail) == ["2 errors", "1 error", nil])
        #expect(rows.map(\.tone) == [.failure, .failure, .success])
    }

    @Test func aTurnBecomesAHeaderWithItsTokensAndCost() {
        let usage = TokenUsage(input: 1_200, output: 340, cacheRead: 8_000)
        let rows = AgentLogPresentation.rows(from: entries(.turnUsage(turn: 3, usage: usage, costUSD: 0.0213)), phase: .idle)
        #expect(rows[0].isTurnHeader)
        #expect(rows[0].title == "Turn 3")
        #expect(rows[0].detail == "1.2k in · 340 out · 8k cached · $0.02")
    }

    @Test func anUnpricedTurnLeavesOutTheCost() {
        let rows = AgentLogPresentation.rows(
            from: entries(.turnUsage(turn: 1, usage: TokenUsage(input: 10, output: 5), costUSD: nil)), phase: .idle)
        #expect(rows[0].detail == "10 in · 5 out")
    }

    @Test func readsAndListingsWithoutAnEffectEntryStillShow() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "list_files"), .toolCall(name: "read_file", target: "App.swift"),
                          .turnUsage(turn: 2, usage: TokenUsage(), costUSD: 0)), phase: .thinking(turn: 2))
        #expect(rows.map(\.title) == ["Listed files", "Read", "Turn 2"])
        #expect(rows[1].fileName == "App.swift")
        #expect(rows.allSatisfy { !$0.isPending })
    }

    @Test func theLastToolCallIsPendingOnlyWhileThatToolRuns() {
        let log = entries(.toolCall(name: "build"))
        #expect(AgentLogPresentation.rows(from: log, phase: .building).last?.isPending == true)
        #expect(AgentLogPresentation.rows(from: log, phase: .building).last?.title == "Building")
        #expect(AgentLogPresentation.rows(from: log, phase: .thinking(turn: 4)).last?.isPending == false)
    }

    @Test func aPendingWriteNamesTheFile() {
        let row = AgentLogPresentation.rows(from: entries(.toolCall(name: "write_file", target: "Model.swift")),
                                            phase: .tool(name: "write_file")).last
        #expect(row?.isPending == true)
        #expect(row?.title == "Writing")
        #expect(row?.fileName == "Model.swift")
    }

    @Test func aPendingEditNamesTheFileAndItsResultIsTheFileCard() {
        let pending = AgentLogPresentation.rows(from: entries(.toolCall(name: "edit_file", target: "Model.swift")),
                                                phase: .tool(name: "edit_file")).last
        #expect(pending?.title == "Editing")
        #expect(pending?.fileName == "Model.swift")
        let done = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "edit_file", target: "Model.swift"),
                          .fileWritten(name: "Model.swift", bytes: 10, linesAdded: 1, linesRemoved: 1)), phase: .idle)
        #expect(done.count == 1)
        #expect(AgentLogPresentation.label(of: "edit_file") == "Edit file")
    }

    @Test func aToolErrorReplacesItsCallAndKeepsTheMessage() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "read_file", target: "Nope.swift"),
                          .toolError(name: "read_file", message: "No file named Nope.swift.")), phase: .idle)
        #expect(rows.count == 1)
        #expect(rows[0].title == "Read file failed")
        #expect(rows[0].message == "No file named Nope.swift.")
        #expect(rows[0].tone == .warning)
    }

    @Test func rowIDsAreStableAsTheLogGrows() {
        let first = AgentLogPresentation.rows(from: entries(.toolCall(name: "list_files")), phase: .tool(name: "list_files"))
        let later = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "list_files"), .turnUsage(turn: 2, usage: TokenUsage(), costUSD: 0)), phase: .idle)
        #expect(first[0].id == later[0].id)
    }

    private let shotRef = ScreenshotRef(run: "app-run-2", file: "ts-agent-Foo/app-run-2/shot.jpg", bytes: 900, width: 4, height: 3, screen: nil)

    @Test func aRunWithAScreenshotCarriesItOnItsRow() {
        let rows = AgentLogPresentation.rows(
            from: entries(.ranApp(outcome: .running, ranForMs: 5000, final: false, screenshot: shotRef,
                                  shot: ScreenshotRecord(runId: "app-run-2", bytes: 900, blank: false))), phase: .idle)
        #expect(rows.first?.screenshot == shotRef)
    }

    @Test func aBlankOrMissingScreenshotLeavesTheRowPlain() {
        let blank = entries(.ranApp(outcome: .running, ranForMs: 5000, final: false, screenshot: nil,
                                    shot: ScreenshotRecord(runId: "app-run-2", bytes: 90, blank: true)))
        #expect(AgentLogPresentation.rows(from: blank, phase: .idle).first?.screenshot == nil)
        let none = entries(.ranApp(outcome: .running, ranForMs: 5000, final: false))
        #expect(AgentLogPresentation.rows(from: none, phase: .idle).first?.screenshot == nil)
    }
}
