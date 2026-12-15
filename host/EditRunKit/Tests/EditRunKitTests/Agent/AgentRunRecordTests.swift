import Testing
import Foundation
@testable import EditRunKit

private func record(outcome: String = "succeeded", detail: String? = nil) -> AgentRunRecord {
    AgentRunRecord(prompt: "a counter", model: "claude-opus-5-5", servedModels: ["claude-opus-5-5"],
                   turns: 3, builds: 2, failedBuilds: 1, outcome: outcome, outcomeDetail: detail,
                   usage: TokenUsage(input: 10, output: 20, cacheRead: 30, cacheWrite: 40),
                   estimatedCostUSD: 0.5, wallTimeSeconds: 12.5,
                   files: [.init(name: "App.swift", contents: "import SwiftUI\n")])
}

@Suite struct AgentRunRecordTests {
    @Test func roundTripsThroughJSON() throws {
        let r = record()
        #expect(try AgentRunRecord.decode(r.encoded()) == r)
    }

    @Test func aChatRequestsIndexRoundTripsAndOlderRecordsWithoutOneStillDecode() throws {
        let chat = AgentRunRecord(prompt: "p", model: "m", servedModels: [], turns: 1, builds: 0, failedBuilds: 0,
                                  outcome: "succeeded", outcomeDetail: nil, usage: TokenUsage(), estimatedCostUSD: nil,
                                  wallTimeSeconds: 0, files: [], threadRequest: 2)
        #expect(try AgentRunRecord.decode(chat.encoded()).threadRequest == 2)
        #expect(try AgentRunRecord.decode(record().encoded()).threadRequest == nil)
        let legacy = try String(decoding: record().encoded(), as: UTF8.self)
        #expect(!legacy.contains("threadRequest"))
        #expect(try AgentRunRecord.decode(Data(legacy.utf8)).threadRequest == nil)
    }

    @Test func theChatsIDAndTitleAreWrittenOnlyWhenSetAndOlderRecordsStillDecode() throws {
        let id = UUID()
        let titled = AgentRunRecord(prompt: "p", model: "m", servedModels: [], turns: 1, builds: 0, failedBuilds: 0,
                                    outcome: "succeeded", outcomeDetail: nil, usage: TokenUsage(), estimatedCostUSD: nil,
                                    wallTimeSeconds: 0, files: [], threadRequest: 0, chatID: id, chatTitle: "Counter App")
        let decoded = try AgentRunRecord.decode(titled.encoded())
        #expect(decoded.chatID == id && decoded.chatTitle == "Counter App")

        let plain = try String(decoding: record().encoded(), as: UTF8.self)
        #expect(!plain.contains("chatTitle") && !plain.contains("chatID"))
        let old = try AgentRunRecord.decode(Data(plain.utf8))
        #expect(old.chatID == nil && old.chatTitle == nil)
    }

    @Test func retitlingCopiesTheRecordWithANewTitle() {
        let retitled = record().settingChat(id: UUID(), title: "New Name")
        #expect(retitled.chatTitle == "New Name")
        #expect(retitled.prompt == record().prompt)
    }

    @Test func questionRoundsRoundTripAndOlderRecordsDecodeWithoutThem() throws {
        let asked = AgentRunRecord(prompt: "p", model: "m", servedModels: [], turns: 1, builds: 0, failedBuilds: 0,
                                   outcome: "succeeded", outcomeDetail: nil, usage: TokenUsage(), estimatedCostUSD: nil,
                                   wallTimeSeconds: 0, files: [], questions: [QuestionRound(asked: 3, answered: 2)])
        #expect(try AgentRunRecord.decode(asked.encoded()).questions == [QuestionRound(asked: 3, answered: 2)])
        let legacy = try String(decoding: record().encoded(), as: UTF8.self)
        #expect(!legacy.contains("questions"))
        #expect(try AgentRunRecord.decode(Data(legacy.utf8)).questions == nil)
    }

    @Test func guidanceCountsRoundTripAndOlderRecordsDecodeWithoutThem() throws {
        let counted = AgentRunRecord(prompt: "p", model: "m", servedModels: [], turns: 1, builds: 0, failedBuilds: 0,
                                     outcome: "succeeded", outcomeDetail: nil, usage: TokenUsage(), estimatedCostUSD: nil,
                                     wallTimeSeconds: 0, files: [], designGuideReads: 2, docsLookups: 1)
        let decoded = try AgentRunRecord.decode(counted.encoded())
        #expect(decoded.designGuideReads == 2 && decoded.docsLookups == 1)
        let legacy = try String(decoding: record().encoded(), as: UTF8.self)
        #expect(!legacy.contains("designGuideReads") && !legacy.contains("docsLookups"))
        let old = try AgentRunRecord.decode(Data(legacy.utf8))
        #expect(old.designGuideReads == nil && old.docsLookups == nil)
    }

    @Test func assetFieldsRoundTripAndOlderRecordsDecodeWithoutThem() throws {
        let withAssets = AgentRunRecord(prompt: "p", model: "m", servedModels: [], turns: 1, builds: 0, failedBuilds: 0,
                                        outcome: "succeeded", outcomeDetail: nil, usage: TokenUsage(), estimatedCostUSD: nil,
                                        wallTimeSeconds: 0, files: [],
                                        downloads: [AssetDownloadRecord(host: "example.com", bytes: 9, name: "a.png")],
                                        assetsWritten: [AssetWriteRecord(name: "d.json", bytes: 4)])
        let decoded = try AgentRunRecord.decode(withAssets.encoded())
        #expect(decoded.downloads == [AssetDownloadRecord(host: "example.com", bytes: 9, name: "a.png")])
        #expect(decoded.assetsWritten == [AssetWriteRecord(name: "d.json", bytes: 4)])
        let legacy = try String(decoding: record().encoded(), as: UTF8.self)
        #expect(!legacy.contains("downloads") && !legacy.contains("assetsWritten"))
        let old = try AgentRunRecord.decode(Data(legacy.utf8))
        #expect(old.downloads == nil && old.assetsWritten == nil)
    }

    @Test func attachmentFieldsRoundTripAndOlderRecordsDecodeWithoutThem() throws {
        let shot = AttachmentRef(name: "shot.png", kind: .image, bytes: 2_048)
        let withAttachments = AgentRunRecord(prompt: "p", model: "m", servedModels: [], turns: 1, builds: 0, failedBuilds: 0,
                                             outcome: "succeeded", outcomeDetail: nil, usage: TokenUsage(), estimatedCostUSD: nil,
                                             wallTimeSeconds: 0, files: [], attachments: [shot],
                                             addedToApp: [AddedToAppRecord(attachment: "data.json", asset: "deck.json")])
        let decoded = try AgentRunRecord.decode(withAttachments.encoded())
        #expect(decoded.attachments == [shot])
        #expect(decoded.addedToApp == [AddedToAppRecord(attachment: "data.json", asset: "deck.json")])
        let text = String(decoding: try withAttachments.encoded(), as: UTF8.self)
        #expect(text.contains("\"kind\" : \"image\"") && text.contains("\"asset\" : \"deck.json\""))
        let legacy = String(decoding: try record().encoded(), as: UTF8.self)
        #expect(!legacy.contains("attachments") && !legacy.contains("addedToApp"))
        let old = try AgentRunRecord.decode(Data(legacy.utf8))
        #expect(old.attachments == nil && old.addedToApp == nil)
    }

    @Test func screenshotsRoundTripOmitWhenNilAndOlderRecordsDecodeWithoutThem() throws {
        let shots = [ScreenshotRecord(runId: "app-run-1", bytes: 40_000, blank: false),
                     ScreenshotRecord(runId: "app-run-2", bytes: 900, blank: true)]
        let with = AgentRunRecord(prompt: "p", model: "m", servedModels: [], turns: 1, builds: 0, failedBuilds: 0,
                                  outcome: "succeeded", outcomeDetail: nil, usage: TokenUsage(), estimatedCostUSD: nil,
                                  wallTimeSeconds: 0, files: [], screenshots: shots)
        let encoded = try with.encoded()
        #expect(try AgentRunRecord.decode(encoded).screenshots == shots)
        let text = String(decoding: encoded, as: UTF8.self)
        #expect(text.contains("\"runId\" : \"app-run-2\"") && text.contains("\"blank\" : true"))
        let legacy = String(decoding: try record().encoded(), as: UTF8.self)
        #expect(!legacy.contains("screenshots"))
        #expect(try AgentRunRecord.decode(Data(legacy.utf8)).screenshots == nil)
    }

    @Test func addedToAppRecordsComeFromTheLogInOrder() {
        let log = [AgentLogEntry(id: 0, kind: .addedToApp(attachment: "a.json", asset: "a.json", bytes: 1)),
                   AgentLogEntry(id: 1, kind: .viewedAttachment(name: "x.png")),
                   AgentLogEntry(id: 2, kind: .addedToApp(attachment: "b.png", asset: "logo.png", bytes: 2))]
        #expect(AddedToAppRecord.records(in: log) == [AddedToAppRecord(attachment: "a.json", asset: "a.json"),
                                                      AddedToAppRecord(attachment: "b.png", asset: "logo.png")])
        #expect(AddedToAppRecord.records(in: []) == nil)
    }

    @Test func writesAVersionAndTheDocumentedFields() throws {
        let text = String(decoding: try record().encoded(), as: UTF8.self)
        for field in ["\"schema\" : 1", "\"prompt\"", "\"model\"", "\"servedModels\"", "\"turns\"", "\"builds\"",
                      "\"failedBuilds\"", "\"outcome\"", "\"cacheRead\"", "\"cacheWrite\"", "\"estimatedCostUSD\"",
                      "\"wallTimeSeconds\"", "\"files\""] {
            #expect(text.contains(field), "missing \(field)")
        }
    }

    @Test func aRunWhoseBackendHeldTheKeyNeverRecordsIt() async throws {
        let echo = "invalid x-api-key \(sentinelKey)"
        let backend = ClaudeBackend(apiKey: sentinelKey, model: .opus, transport: FakeTransport([FakeTransport.status(400, body: echo)]))
        var detail = ""
        do {
            _ = try await backend.turn(system: "", messages: [AgentMessage(role: .user, content: [.text("x")])],
                                       tools: [], onDelta: { _ in })
        } catch { detail = error.localizedDescription }
        let json = String(decoding: try record(outcome: "apiError", detail: detail).encoded(), as: UTF8.self)
        #expect(!detail.isEmpty)
        #expect(!json.contains(sentinelKey))
    }
}

@Suite struct EvalSummaryTests {
    private func result(compiled: Bool, attempts: Int = 1, cost: Double? = 1, seconds: Double = 10) -> EvalResult {
        EvalResult(prompt: "p", compiled: compiled, buildAttempts: attempts, turns: 4, usage: TokenUsage(),
                   costUSD: cost, seconds: seconds)
    }

    @Test func aggregatesAMixedRun() {
        let s = EvalSummary.make([result(compiled: true, attempts: 1, cost: 1, seconds: 10),
                                  result(compiled: false, attempts: 4, cost: 3, seconds: 30),
                                  result(compiled: true, attempts: 2, cost: 2, seconds: 20)])
        #expect(s.count == 3)
        #expect(s.compiledCount == 2)
        #expect(abs(s.compileRate - 2.0 / 3.0) < 1e-12)
        #expect(abs(s.meanBuildAttempts - 7.0 / 3.0) < 1e-12)
        #expect(s.meanCostUSD == 2)
        #expect(s.medianCostUSD == 2)
        #expect(s.medianSeconds == 20)
    }

    @Test func noCompilesGivesAZeroRateButStillAggregatesTheRest() {
        let s = EvalSummary.make([result(compiled: false, attempts: 4), result(compiled: false, attempts: 4)])
        #expect(s.compileRate == 0)
        #expect(s.compiledCount == 0)
        #expect(s.meanBuildAttempts == 4)
    }

    @Test func allCompiled() {
        let s = EvalSummary.make([result(compiled: true), result(compiled: true)])
        #expect(s.compileRate == 1)
    }

    @Test func medianOfAnEvenCountAveragesTheMiddlePair() {
        let s = EvalSummary.make([1, 2, 3, 10].map { result(compiled: true, cost: $0, seconds: $0) })
        #expect(s.medianCostUSD == 2.5)
        #expect(s.medianSeconds == 2.5)
    }

    @Test func unpricedRunsAreLeftOutOfTheCostStatistics() {
        let s = EvalSummary.make([result(compiled: true, cost: nil), result(compiled: true, cost: 4)])
        #expect(s.meanCostUSD == 4)
        #expect(EvalSummary.make([result(compiled: true, cost: nil)]).meanCostUSD == nil)
    }

    @Test func anEmptyRunIsAllZeros() {
        let s = EvalSummary.make([])
        #expect(s.count == 0 && s.compileRate == 0 && s.meanBuildAttempts == 0)
        #expect(s.meanCostUSD == nil && s.medianCostUSD == nil && s.medianSeconds == 0)
    }
}

@Suite struct EvalPromptsTests {
    @Test func tenDistinctNonEmptySingleLinePrompts() {
        #expect(EvalPrompts.all.count == 10)
        #expect(Set(EvalPrompts.all).count == 10)
        for p in EvalPrompts.all {
            #expect(!p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!p.contains("\n"))
        }
    }
}

@Suite struct AgentProjectNameTests {
    @Test func firstThreeWordsTitleCased() {
        #expect(AgentProjectName.derive("flashcard quiz for geography capitals trivia", existing: []) == "Flashcard Quiz")
        #expect(AgentProjectName.derive("daily water intake log tracker widget", existing: []) == "Daily Water Intake")
    }

    @Test func punctuationSeparatesWordsAndEndsTheName() {
        #expect(AgentProjectName.derive("Make a tip-calculator, please!", existing: []) == "Make Tip Calculator")
    }

    @Test func leadingArticlesAndFillerWordsAreDropped() {
        #expect(AgentProjectName.derive("A habit tracker with a list of habits, a daily check-off for each one", existing: []) == "Habit Tracker")
        #expect(AgentProjectName.derive("A counter app with a big number in the middle", existing: []) == "Counter")
        #expect(AgentProjectName.derive("A tip calculator: enter a bill amount", existing: []) == "Tip Calculator")
        #expect(AgentProjectName.derive("a tip calculator with history and more", existing: []) == "Tip Calculator")
        #expect(AgentProjectName.derive("A to-do list where I can add tasks", existing: []) == "To Do List")
    }

    @Test func fillerWordsAreDroppedAnywhereAndMatchedCaseInsensitively() {
        #expect(AgentProjectName.derive("THE Weather APP", existing: []) == "Weather")
        #expect(AgentProjectName.derive("A simple small app that tracks my sleep", existing: []) == "Tracks Sleep")
    }

    @Test func aLaterClauseSuppliesTheNameWhenTheFirstIsAllFiller() {
        #expect(AgentProjectName.derive("A simple app, tip calculator", existing: []) == "Tip Calculator")
    }

    @Test func aPromptOfOnlyFillerFallsBack() {
        #expect(AgentProjectName.derive("an app", existing: []) == "Agent App")
        #expect(AgentProjectName.derive("I", existing: []) == "Agent App")
    }

    @Test func emojiAreDropped() {
        #expect(AgentProjectName.derive("🎲 dice roller 🎲", existing: []) == "Dice Roller")
    }

    @Test(arguments: ["", "   ", "🎲🎲", "!!!"])
    func fallsBackWhenThereAreNoWords(prompt: String) {
        #expect(AgentProjectName.derive(prompt, existing: []) == "Agent App")
    }

    @Test func descriptiveAdjectivesAreFillerSoTheSubjectGivesTheName() {
        #expect(AgentProjectName.derive("A beautifully designed finger painting app with multiple tools", existing: []) == "Finger Painting")
        #expect(AgentProjectName.derive("a clean modern budget planner", existing: []) == "Budget Planner")
    }

    @Test func capsAtTwentyCharactersOnAWordBoundary() {
        let name = AgentProjectName.derive("extraordinarily comprehensive multipurpose calculator", existing: [])
        #expect(name.count <= AgentProjectName.maxLength)
        #expect(name == "Extraordinarily")
        let two = AgentProjectName.derive("weather forecast dashboard widget thing", existing: [])
        #expect(two.count <= AgentProjectName.maxLength)
        #expect(two == "Weather Forecast")
    }

    @Test func aSingleLongWordIsNeverCutMidWord() {
        #expect(AgentProjectName.derive("internationalization", existing: []) == "Internationalization")
    }

    @Test func duplicatesGetANumericSuffix() {
        #expect(AgentProjectName.derive("a tip calculator", existing: ["Tip Calculator"]) == "Tip Calculator 2")
        #expect(AgentProjectName.derive("tip calculator", existing: ["Tip Calculator", "tip calculator 2"]) == "Tip Calculator 3")
    }

    @Test func suffixedNamesStillFitInTwentyCharacters() {
        let long = AgentProjectName.derive("weather forecast dashboard", existing: [])
        let second = AgentProjectName.derive("weather forecast dashboard", existing: [long])
        #expect(second.count <= AgentProjectName.maxLength)
        #expect(second == "Weather Forecast 2")
    }
}
