import Testing
import Foundation
@testable import EditRunKit

private func obj(_ text: String) -> JSONValue { try! JSONValue.parse(text) }

@Suite struct GrepFilesToolValidatorTests {
    @Test func aMinimalCallGetsTheDefaults() {
        #expect(ToolValidator.validate(name: "grep_files", input: obj(#"{"pattern":"body"}"#))
                == .success(.grepFiles(GrepQuery(pattern: "body", file: nil, isRegex: false, maxResults: 50))))
    }

    @Test func allArgumentsDecode() {
        let input = obj(#"{"pattern":"a.b","file":"A.swift","regex":true,"max_results":5}"#)
        #expect(ToolValidator.validate(name: "grep_files", input: input)
                == .success(.grepFiles(GrepQuery(pattern: "a.b", file: "A.swift", isRegex: true, maxResults: 5))))
    }

    @Test func maxResultsIsClampedTo1Through50() {
        for (raw, expected) in [(0, 1), (-3, 1), (500, 50)] {
            let call = ToolValidator.validate(name: "grep_files", input: obj(#"{"pattern":"x","max_results":\#(raw)}"#))
            #expect(call == .success(.grepFiles(GrepQuery(pattern: "x", file: nil, isRegex: false, maxResults: expected))))
        }
    }

    @Test func aMissingOrEmptyPatternIsRejected() {
        #expect(ToolValidator.validate(name: "grep_files", input: obj("{}")) != .success(.build))
        guard case .failure = ToolValidator.validate(name: "grep_files", input: obj("{}")) else { Issue.record("expected failure"); return }
        guard case .failure(let error) = ToolValidator.validate(name: "grep_files", input: obj(#"{"pattern":""}"#)) else {
            Issue.record("expected failure"); return
        }
        #expect(error.message.contains("empty"))
    }

    @Test func aRegexOver200CharactersIsRejected() {
        let long = String(repeating: "a", count: 201)
        guard case .failure = ToolValidator.validate(name: "grep_files", input: obj(#"{"pattern":"\#(long)","regex":true}"#)) else {
            Issue.record("expected failure"); return
        }
        // The same length is fine as a plain substring.
        guard case .success = ToolValidator.validate(name: "grep_files", input: obj(#"{"pattern":"\#(long)"}"#)) else {
            Issue.record("expected success"); return
        }
    }

    @Test func anInvalidRegexIsRejected() {
        guard case .failure(let error) = ToolValidator.validate(name: "grep_files", input: obj(#"{"pattern":"([","regex":true}"#)) else {
            Issue.record("expected failure"); return
        }
        #expect(error.message.contains("not valid"))
    }

    @Test func aFileNameWithAFolderIsRejected() {
        guard case .failure = ToolValidator.validate(name: "grep_files", input: obj(#"{"pattern":"x","file":"../A.swift"}"#)) else {
            Issue.record("expected failure"); return
        }
    }
}
