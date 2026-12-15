import Testing
@testable import EditRunKit

@Suite struct AgentMarkdownTests {
    @Test func readsHeadingsParagraphsAndListsInOrder() {
        let blocks = AgentMarkdown.blocks(from: """
        ## Missing features

        The app has **one** screen
        and no settings.

        - Dark mode
          - with a toggle
        1. First
        2. Second
        """)
        #expect(blocks == [
            .heading(level: 2, text: "Missing features"),
            .paragraph("The app has **one** screen\nand no settings."),
            .bullet(text: "Dark mode", indent: 0),
            .bullet(text: "with a toggle", indent: 1),
            .numbered(number: 1, text: "First", indent: 0),
            .numbered(number: 2, text: "Second", indent: 0),
        ])
    }

    @Test func listIndentIsCappedSoDeepNestingStaysOnScreen() {
        let deep = String(repeating: " ", count: 40) + "- far in"
        #expect(AgentMarkdown.blocks(from: deep) == [.bullet(text: "far in", indent: AgentMarkdown.maxListIndent)])
        #expect(AgentMarkdown.maxListIndent == 5)
    }

    @Test func keepsFencedCodeVerbatimEvenWhenItLooksLikeMarkdown() {
        let blocks = AgentMarkdown.blocks(from: "Try:\n```swift\n# not a heading\n- not a bullet\n```\nDone")
        #expect(blocks == [.paragraph("Try:"), .code("# not a heading\n- not a bullet"), .paragraph("Done")])
    }

    @Test func anUnterminatedFenceStillShowsItsCode() {
        #expect(AgentMarkdown.blocks(from: "```\nlet x = 1") == [.code("let x = 1")])
    }

    @Test func readsQuotesAndRules() {
        #expect(AgentMarkdown.blocks(from: "> note\n> more\n\n---") == [.quote("note\nmore"), .rule])
    }

    @Test func aHashWithoutASpaceIsJustText() {
        #expect(AgentMarkdown.blocks(from: "#hashtag") == [.paragraph("#hashtag")])
    }

    @Test func noTextHasNoBlocks() {
        #expect(AgentMarkdown.blocks(from: " \n\n").isEmpty)
    }
}
