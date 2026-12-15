import Testing
import Foundation
@testable import EditRunKit

@Suite struct FileEditsTests {
    private func edit(_ old: String, _ new: String, all: Bool = false) -> FileEdit {
        FileEdit(oldText: old, newText: new, replaceAll: all)
    }

    @Test func aSingleEditReplacesTheOneMatch() {
        let result = FileEdits.apply([edit("Text(\"Hi\")", "Text(\"Hello\")")], to: "VStack {\n    Text(\"Hi\")\n}\n")
        #expect(result == .success("VStack {\n    Text(\"Hello\")\n}\n"))
    }

    @Test func editsApplyInOrderAndEachSeesTheLastOnesOutput() {
        let result = FileEdits.apply([edit("1", "2"), edit("x = 2", "y = 2")], to: "x = 1\n")
        // The second edit only matches because the first already ran.
        #expect(result == .success("y = 2\n"))
    }

    @Test func aFailingEditLeavesNothingAppliedAndNamesTheEdit() {
        let result = FileEdits.apply([edit("one", "1"), edit("missing", "x")], to: "one two\n")
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.index == 2)
        #expect(error.message.contains("Edit 2"))
    }

    @Test func notFoundTellsTheAgentToReadTheFile() {
        let result = FileEdits.apply([edit("nope", "x")], to: "hello\n")
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.kind == .notFound)
        #expect(error.message.contains("read_file"))
    }

    @Test func anAmbiguousMatchSaysHowManyAndHowToFixIt() {
        let result = FileEdits.apply([edit("x", "y")], to: "x\nx\nx\n")
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.kind == .ambiguous(3))
        #expect(error.message.contains("3 times"))
        #expect(error.message.contains("replace_all"))
    }

    @Test func overlappingMatchesAreAmbiguous() {
        // "}\n}" sits at offsets 0 and 2: replacing the first would silently edit the wrong braces.
        let result = FileEdits.apply([edit("}\n}", "}")], to: "}\n}\n}")
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.kind == .ambiguous(2))
    }

    @Test func replaceAllReplacesEveryNonOverlappingMatch() {
        #expect(FileEdits.apply([edit("aa", "b", all: true)], to: "aaaaa") == .success("bba"))
    }

    @Test func anEditThatChangesNothingIsAnError() {
        let result = FileEdits.apply([edit("same", "same")], to: "same\n")
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.kind == .noChange)
    }

    @Test func emptyOldTextIsAnError() {
        let result = FileEdits.apply([edit("", "x")], to: "abc")
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.kind == .emptyOldText)
    }

    @Test func matchingIsExactBytesNotCharacters() {
        // "\r\n" is one Character in Swift, but an edit of "\n" must still find the byte inside it, and "é" written
        // as e + combining accent must not match the precomposed "é".
        #expect(FileEdits.apply([edit("\n", "!")], to: "a\r\nb") == .success("a\r!b"))
        let result = FileEdits.apply([edit("e\u{301}", "x")], to: "caf\u{E9}")
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.kind == .notFound)
    }
}
