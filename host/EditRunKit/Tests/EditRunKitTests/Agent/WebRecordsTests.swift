import Testing
import Foundation
@testable import EditRunKit

private func entries(_ kinds: AgentLogEntry.Kind...) -> [AgentLogEntry] {
    kinds.enumerated().map { AgentLogEntry(id: $0.offset, kind: $0.element) }
}

private let readEntry = AgentLogEntry.Kind.readPage(url: "https://api.example.org/tides", title: "Tide API", host: "api.example.org", slice: .section(3), bytes: 2_048)
private let searchEntry = AgentLogEntry.Kind.searchedWeb(query: "noaa tide api", results: 5)

@Suite struct WebFeedRowTests {
    @Test func aReadShowsTheTitleHostAndSliceAndFoldsItsCall() {
        let rows = AgentLogPresentation.rows(from: entries(.toolCall(name: "read_page", target: "https://api.example.org/tides"), readEntry),
                                             phase: .thinking(turn: 2))
        #expect(rows.map(\.title) == ["Read Tide API"])
        #expect(rows[0].detail == "api.example.org · section 3")
        #expect(rows[0].symbol == "globe")
    }

    @Test(arguments: [(PageSlice.outline, "outline"), (.section(2), "section 2"), (.query("station id"), "“station id”"), (.links, "links")])
    func eachSliceHasItsOwnLabel(slice: PageSlice, label: String) {
        #expect(slice.label == label)
        let rows = AgentLogPresentation.rows(from: entries(.readPage(url: "https://e.com", title: "T", host: "e.com", slice: slice, bytes: 1)),
                                             phase: .idle)
        #expect(rows[0].detail == "e.com · \(label)")
    }

    @Test func aSearchShowsTheQueryAndResultCount() {
        let rows = AgentLogPresentation.rows(from: entries(.toolCall(name: "web_search", target: "noaa tide api"), searchEntry),
                                             phase: .thinking(turn: 2))
        #expect(rows.map(\.title) == ["Searched the web: “noaa tide api”"])
        #expect(rows[0].detail == "5 results")
        #expect(rows[0].symbol == "magnifyingglass")
        let one = AgentLogPresentation.rows(from: entries(.searchedWeb(query: "q", results: 1)), phase: .idle)
        #expect(one[0].detail == "1 result")
    }

    @Test func aPendingReadAndAFailedSearchHaveTheirOwnRows() {
        let pending = AgentLogPresentation.rows(from: entries(.toolCall(name: "read_page", target: "https://e.com/a")), phase: .tool(name: "read_page"))
        #expect(pending.map(\.title) == ["Reading"])
        #expect(pending[0].isPending)
        let failed = AgentLogPresentation.rows(from: entries(.toolCall(name: "web_search", target: "q"),
                                                             .toolError(name: "web_search", message: "no key")), phase: .idle)
        #expect(failed.map(\.title) == ["Search the web failed"])
    }

    @Test func webRowsDoNotCountInTheDigest() {
        let digest = AgentRequestDigest(log: entries(readEntry, searchEntry), wallTimeSeconds: 5, costUSD: nil, filesChanged: [])
        #expect(digest.stats == "0 turns · 0 builds · 5s")
    }
}

@Suite struct WebRecordTests {
    @Test func theRecordListsReadsAndSearchesInOrder() {
        let log = entries(readEntry, searchEntry, .readPage(url: "https://e.com", title: "T", host: "e.com", slice: .query("q"), bytes: 10))
        #expect(WebReadRecord.records(in: log) == [WebReadRecord(url: "https://api.example.org/tides", slice: "section 3", bytes: 2_048),
                                                   WebReadRecord(url: "https://e.com", slice: "“q”", bytes: 10)])
        #expect(WebSearchRecord.records(in: log) == [WebSearchRecord(query: "noaa tide api", results: 5)])
        #expect(WebReadRecord.records(in: []) == nil && WebSearchRecord.records(in: []) == nil)
    }

    @Test func agentJSONRoundTripsAndOlderFilesDecodeWithoutThem() throws {
        func make(_ reads: [WebReadRecord]?, _ searches: [WebSearchRecord]?) -> AgentRunRecord {
            AgentRunRecord(prompt: "p", model: "m", servedModels: [], turns: 1, builds: 0, failedBuilds: 0, outcome: "succeeded",
                           outcomeDetail: nil, usage: TokenUsage(), estimatedCostUSD: nil, wallTimeSeconds: 0, files: [],
                           webReads: reads, webSearches: searches)
        }
        let full = make([WebReadRecord(url: "https://e.com", slice: "outline", bytes: 9)], [WebSearchRecord(query: "q", results: 2)])
        let decoded = try AgentRunRecord.decode(full.encoded())
        #expect(decoded.webReads == [WebReadRecord(url: "https://e.com", slice: "outline", bytes: 9)])
        #expect(decoded.webSearches == [WebSearchRecord(query: "q", results: 2)])
        let legacy = String(decoding: try make(nil, nil).encoded(), as: UTF8.self)
        #expect(!legacy.contains("webReads") && !legacy.contains("webSearches"))
        let old = try AgentRunRecord.decode(Data(legacy.utf8))
        #expect(old.webReads == nil && old.webSearches == nil)
        #expect(AgentRunRecord.currentSchema == 1)
    }

    @Test func theRecordNeverMentionsTheKeyField() throws {
        let log = entries(readEntry, searchEntry)
        let text = String(decoding: try JSONEncoder().encode(log), as: UTF8.self)
        #expect(!text.lowercased().contains("token") && !text.lowercased().contains("subscription"))
    }

    @Test func aRequestSummaryKeepsWebRecordsAndOldThreadsStillDecode() throws {
        var summary = AgentRequestSummary(index: 0, prompt: "p", firstMessageIndex: 0, outcome: "succeeded", outcomeDetail: nil,
                                          usage: TokenUsage(), costUSD: nil, filesChanged: [], log: entries(readEntry, searchEntry),
                                          startedAt: Date(timeIntervalSince1970: 1), wallTimeSeconds: 1)
        summary.webReads = WebReadRecord.records(in: summary.log)
        summary.webSearches = WebSearchRecord.records(in: summary.log)
        let data = try JSONEncoder().encode(summary)
        #expect(try JSONDecoder().decode(AgentRequestSummary.self, from: data) == summary)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "webReads"); object.removeValue(forKey: "webSearches")
        let old = try JSONDecoder().decode(AgentRequestSummary.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.webReads == nil && old.webSearches == nil)
    }

    @Test func theTranscriptNamesTheReadAndTheSearch() {
        #expect(AgentProgressLine.event(readEntry) == "read page https://api.example.org/tides (section 3, 2048 bytes)")
        #expect(AgentProgressLine.event(searchEntry) == "searched the web for “noaa tide api” (5 results)")
    }
}
