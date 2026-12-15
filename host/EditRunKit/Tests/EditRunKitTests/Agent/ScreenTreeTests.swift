import Foundation
import Testing
@testable import EditRunKit

@Suite struct ScreenTreeTests {
    private let body = "Text \"Groceries\" 16,59,361,41\n  Button \"Add\" 329,59,44,44 control"

    @Test func theHeaderBecomesAScreenLine() throws {
        let summary = try #require(ScreenTree.summary("screen 393x852\n\(body)"))
        #expect(summary.hasPrefix("Screen (393×852 pt):\n"))
    }

    @Test func elementLinesPassThroughUnchanged() throws {
        let summary = try #require(ScreenTree.summary("screen 393x852\n\(body)\n"))
        #expect(summary == "Screen (393×852 pt):\n\(body)\n\(ScreenTree.unavailable)")   // no ids: nothing a step can name
    }

    @Test func anOverlongTreeIsCutOnALineBoundaryWithinTheCap() throws {
        let lines = (0..<400).map { "Text \"Row \($0)\" 0,\($0),100,20" }
        let raw = "screen 393x852\n" + lines.joined(separator: "\n")
        #expect(raw.utf8.count > 6000)
        let summary = try #require(ScreenTree.summary(raw))
        #expect(summary.utf8.count <= 4096)
        #expect(summary.hasSuffix("… (truncated)\n\(ScreenTree.unavailable)"))   // no ids, and the notice survives the cut
        let kept = summary.split(separator: "\n").dropFirst().dropLast(2)
        #expect(kept.allSatisfy { lines.contains(String($0)) })  // no line cut in half
    }

    @Test func aTreeUnderTheCapIsNotMarkedTruncated() throws {
        #expect(try #require(ScreenTree.summary("screen 393x852\n\(body)")).contains("truncated") == false)
    }

    @Test func theCapIsInjectable() throws {
        let summary = try #require(ScreenTree.summary("screen 10x10\n[0] Text \"a\" 0,0,1,1\n[1] Text \"b\" 0,0,1,1", cap: 40))
        #expect(summary.utf8.count <= 40)
        #expect(summary.hasSuffix("… (truncated)"))
    }

    @Test(arguments: ["", "no header\nText \"x\" 0,0,1,1", "screen 393\nText", "screen axb\n", "Screen 393x852\n"])
    func aMissingOrGarbageHeaderGivesNil(raw: String) {
        #expect(ScreenTree.summary(raw) == nil)
    }

    @Test func anEmptyBodySaysTheElementListIsUnavailable() throws {
        #expect(try #require(ScreenTree.summary("screen 393x852\n")) == "Screen (393×852 pt):\nElement list unavailable: \(ScreenTree.unavailableReason)")
        #expect(try #require(ScreenTree.summary("screen 393x852")) == "Screen (393×852 pt):\n\(ScreenTree.unavailable)")
    }

    /// SwiftUI without accessibility shows only the UIKit chrome around it (a navigation title, a back button): one
    /// element is too few to drive, so the agent is told rather than left to guess.
    @Test func aNearEmptyListKeepsItsLineAndSaysTheListIsUnavailable() throws {
        let summary = try #require(ScreenTree.summary("screen 393x852\n[0] Text \"Groceries\" 16,59,361,41"))
        #expect(summary == "Screen (393×852 pt):\n[0] Text \"Groceries\" (16,59 361×41)\n\(ScreenTree.unavailable)")
    }

    // MARK: P-11 element ids

    @Test func anIdLineGetsItsFrameInPointsForm() throws {
        let raw = "screen 393x852\n[0] Text \"Groceries\" 16,59,361,41\n  [1] Button \"Add\" 20,700,353,44 control"
        let summary = try #require(ScreenTree.summary(raw))
        #expect(summary == "Screen (393×852 pt):\n[0] Text \"Groceries\" (16,59 361×41)\n  [1] Button \"Add\" (20,700 353×44)")
    }

    @Test func aValueIsShownAfterTheLabel() throws {
        let raw = "screen 393x852\n    [7] Toggle \"Done\" = \"1\" 16,300,361,44 control"
        #expect(try #require(ScreenTree.summary(raw)).hasPrefix("Screen (393×852 pt):\n    [7] Toggle \"Done\" = \"1\" (16,300 361×44)"))
    }

    @Test func negativeOriginsKeepTheirSign() throws {
        let raw = "screen 393x852\n[2] Text \"Off screen\" -20,-5,40,10"
        #expect(try #require(ScreenTree.summary(raw)).contains("\n[2] Text \"Off screen\" (-20,-5 40×10)"))
    }

    @Test(arguments: ["[x] Button \"Add\" 1,2,3,4", "[3 Button \"Add\" 1,2,3,4", "[3] Button \"Add\" 1,2,3",
                      "[3] Button \"Add\" a,b,c,d control", "[]  Text \"a\" 1,2,3,4", "[3]"])
    func aMalformedIdLinePassesThroughUnchanged(line: String) throws {
        #expect(try #require(ScreenTree.summary("screen 393x852\n\(line)")) == "Screen (393×852 pt):\n\(line)\n\(ScreenTree.unavailable)")
    }

    @Test func theCapStillKeepsWholeIdLines() throws {
        let raw = "screen 393x852\n" + (0..<400).map { "[\($0)] Text \"Row \($0)\" 0,\($0),100,20" }.joined(separator: "\n")
        let summary = try #require(ScreenTree.summary(raw))
        #expect(summary.utf8.count <= 4096)
        #expect(summary.hasSuffix("… (truncated)"))
        let kept = summary.split(separator: "\n").dropFirst().dropLast()
        #expect(kept.enumerated().allSatisfy { $0.element == "[\($0.offset)] Text \"Row \($0.offset)\" (0,\($0.offset) 100×20)" })
    }
}
