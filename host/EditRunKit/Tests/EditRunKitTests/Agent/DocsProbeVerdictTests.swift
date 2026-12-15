import Testing
@testable import EditRunKit

private func entry(_ path: String = "documentation/swiftui/button", bytes: Int = 4_000, title: String = "Button",
                   abstract: Bool = true, hit: Bool = false) -> DocsProbeEntry {
    DocsProbeEntry(path: path, bytes: bytes, title: title, hasAbstract: abstract, cacheHit: hit)
}

private let passing = [entry(), entry("design/human-interface-guidelines/buttons", title: "Buttons"), entry(hit: true)]

@Suite struct DocsProbeVerdictTests {
    @Test func twoFreshPagesAndACachedRepeatPass() {
        let v = DocsProbeVerdict.evaluate(passing)
        #expect(v.pass && v.reasons.isEmpty)
    }

    @Test func aPageOverTheCapFails() {
        var entries = passing
        entries[1] = entry("design/human-interface-guidelines/buttons", bytes: DocCRenderConverter.maxBytes + 1)
        #expect(DocsProbeVerdict.evaluate(entries).reasons.contains { $0.contains("12288") })
    }

    @Test func aMissingTitleOrAbstractFails() {
        #expect(!DocsProbeVerdict.evaluate([entry(title: ""), passing[1], passing[2]]).pass)
        #expect(!DocsProbeVerdict.evaluate([passing[0], entry("design/human-interface-guidelines/buttons", abstract: false), passing[2]]).pass)
    }

    @Test func aRepeatThatMissedTheCacheFails() {
        let v = DocsProbeVerdict.evaluate([passing[0], passing[1], entry(hit: false)])
        #expect(v.reasons.contains { $0.contains("cache") })
    }

    @Test func aFirstFetchThatWasAlreadyCachedProvedNothingAboutTheNetwork() {
        let v = DocsProbeVerdict.evaluate([entry(hit: true), passing[1], passing[2]])
        #expect(v.reasons.contains { $0.contains("network") })
    }

    @Test func anIncompleteProbeFails() {
        #expect(!DocsProbeVerdict.evaluate(Array(passing.prefix(2))).pass)
    }

    @Test func entriesCountBytesAndFindTheAbstractLine() {
        let withAbstract = DocsPage(title: "Button", label: "SwiftUI › Button",
                                    text: "# Button — Structure\npath: documentation/swiftui/button\nA control.\nDeclaration: struct Button")
        let e = DocsProbeVerdict.entry(path: "documentation/swiftui/button", page: withAbstract, cacheHit: false)
        #expect(e.title == "Button" && e.hasAbstract && e.bytes == withAbstract.text.utf8.count && !e.cacheHit)
        let without = DocsPage(title: "Button", label: "x", text: "# Button\npath: documentation/swiftui/button\nDeclaration: struct Button")
        #expect(!DocsProbeVerdict.entry(path: "p", page: without, cacheHit: false).hasAbstract)
        let headingNext = DocsPage(title: "Button", label: "x", text: "# Button\npath: p\n## Topics\n- A — b")
        #expect(!DocsProbeVerdict.entry(path: "p", page: headingNext, cacheHit: false).hasAbstract)
    }
}
