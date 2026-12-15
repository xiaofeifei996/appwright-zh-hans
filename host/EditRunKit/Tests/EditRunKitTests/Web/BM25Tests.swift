import Testing
@testable import EditRunKit

@Suite struct BM25Tests {
    @Test func tokensAreLowercasedStemmedAndStopwordsDropped() {
        #expect(BM25.tokens("The Station IDs, and the parameters!") == ["station", "id", "parameter"])
    }

    @Test func theChunkWithTheRareQueryWordsRanksFirst() {
        let chunks = ["tides rise and fall twice a day", "the station id parameter names the station", "ferries run on a timetable"]
        let ranked = BM25.rank(query: "station id parameter", chunks: chunks)
        #expect(ranked.first?.index == 1)
    }

    @Test func chunksWithNoQueryWordAreNotReturned() {
        #expect(BM25.rank(query: "zebra", chunks: ["tides", "ferries"]).isEmpty)
        #expect(BM25.rank(query: "the and", chunks: ["tides"]).isEmpty)
    }

    @Test func aRepeatedTermScoresHigherButSaturates() {
        let once = BM25.rank(query: "tide", chunks: ["tide a b c"])[0].score
        let thrice = BM25.rank(query: "tide", chunks: ["tide tide tide a"])[0].score
        let many = BM25.rank(query: "tide", chunks: [String(repeating: "tide ", count: 50) + "a"])[0].score
        #expect(thrice > once)
        #expect(many < once * 4)
    }
}
