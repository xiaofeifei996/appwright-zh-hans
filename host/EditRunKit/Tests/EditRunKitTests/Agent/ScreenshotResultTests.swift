import Testing
@testable import EditRunKit

@Suite struct ScreenshotResultTests {
    private let base = "outcome: running\nranForMs: 5000"
    private let tree = "screen 393x852\n[0] Text \"Hi\" 0,0,10,10\n[1] Button \"Go\" 0,20,10,10"
    private func shot(blank: Bool = false, tree: String? = nil) -> CapturedShot {
        CapturedShot(run: "app-run-2", file: "ts-agent-Foo/app-run-2/shot.jpg", bytes: 4_000, width: 393, height: 852,
                     blank: blank, tree: tree ?? self.tree)
    }

    @Test func anImageKeepsTheTextAndSetsTheRefAndRecord() throws {
        let result = ScreenshotResult.make(base: base, capture: shot(), capReached: false)
        #expect(result.text == base)
        let ref = try #require(result.ref)
        #expect(ref == ScreenshotRef(run: "app-run-2", file: "ts-agent-Foo/app-run-2/shot.jpg", bytes: 4_000, width: 393,
                                     height: 852, screen: "Screen (393×852 pt):\n[0] Text \"Hi\" (0,0 10×10)\n[1] Button \"Go\" (0,20 10×10)"))
        #expect(result.record == ScreenshotRecord(runId: "app-run-2", bytes: 4_000, blank: false))
    }

    @Test func anImageWithAnUnusableTreeStillGetsARefWithoutAScreenBlock() throws {
        let result = ScreenshotResult.make(base: base, capture: shot(tree: "garbage"), capReached: false)
        #expect(try #require(result.ref).screen == nil)
    }

    @Test func aMissingPNGSaysTheAppExitedAndHasNoRefOrRecord() {
        let result = ScreenshotResult.make(base: base, capture: nil, capReached: false)
        #expect(result.text == base + "\nNo screenshot: the app exited before the capture time.")
        #expect(result.ref == nil && result.record == nil)
    }

    @Test func aBlankImageSaysSoKeepsTheTreeAndSendsNoImage() {
        let result = ScreenshotResult.make(base: base, capture: shot(blank: true), capReached: false)
        #expect(result.text == base + "\nScreenshot came back blank.\nScreen (393×852 pt):\n[0] Text \"Hi\" (0,0 10×10)\n[1] Button \"Go\" (0,20 10×10)")
        #expect(result.ref == nil)
        #expect(result.record == ScreenshotRecord(runId: "app-run-2", bytes: 4_000, blank: true))
    }

    @Test func aBlankImageWithAnEmptyTreeAddsNoScreenBlock() {
        let result = ScreenshotResult.make(base: base, capture: shot(blank: true, tree: "screen 393x852\n"), capReached: false)
        #expect(result.text == base + "\nScreenshot came back blank.")
    }

    @Test func theCapMessageWinsEvenWhenAShotExists() {
        let result = ScreenshotResult.make(base: base, capture: shot(), capReached: true)
        #expect(result.text == base + "\nNo screenshot: the limit of 12 per request is reached.")
        #expect(result.ref == nil && result.record == nil)
    }

    @Test func aLongTreeIsCappedOnTheRef() throws {
        let long = "screen 393x852\n" + (0..<500).map { "Text \"Row \($0)\" 0,\($0),100,20" }.joined(separator: "\n")
        let screen = try #require(ScreenshotResult.make(base: base, capture: shot(tree: long), capReached: false).ref?.screen)
        #expect(screen.utf8.count <= ScreenTree.defaultCap)
    }
}
