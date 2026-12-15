import Testing
import Foundation
@testable import EditRunKit

private func obj(_ text: String) -> JSONValue { try! JSONValue.parse(text) }

private func message(_ result: Result<ToolCall, ToolInputError>) -> String? {
    if case .failure(let e) = result { e.message } else { nil }
}

@Suite struct EditFileToolTests {
    @Test func validInputDecodesEveryEditInOrder() {
        let input = obj(#"{"name":"A.swift","edits":[{"old_text":"a","new_text":"b","replace_all":false},{"old_text":"c","new_text":"d","replace_all":true}]}"#)
        #expect(ToolValidator.validate(name: "edit_file", input: input)
                == .success(.editFile(name: "A.swift", edits: [FileEdit(oldText: "a", newText: "b"),
                                                               FileEdit(oldText: "c", newText: "d", replaceAll: true)])))
    }

    @Test(arguments: [#"{"name":"A.swift"}"#, #"{"name":"A.swift","edits":[]}"#, #"{"name":"A.swift","edits":"x"}"#])
    func missingOrEmptyEditsAreRejected(json: String) {
        #expect(message(ToolValidator.validate(name: "edit_file", input: obj(json))) != nil)
    }

    @Test(arguments: [#"[{"old_text":"a","replace_all":false}]"#, #"[{"old_text":1,"new_text":"b","replace_all":false}]"#, #"["a"]"#,
                      #"[{"old_text":"a","new_text":"b","replace_all":false,"extra":1}]"#,
                      #"[{"old_text":"a","new_text":"b","replace_all":"yes"}]"#,
                      #"[{"old_text":"a","new_text":"b"}]"#])  // replace_all is required: strict schemas budget optionals
    func malformedEditsAreRejectedWithTheEditNumber(edits: String) throws {
        let m = try #require(message(ToolValidator.validate(name: "edit_file",
                                                           input: obj(#"{"name":"A.swift","edits":\#(edits)}"#))))
        #expect(m.contains("1"))
    }

    @Test func aBadNameIsRejected() {
        let input = obj(#"{"name":"../A.swift","edits":[{"old_text":"a","new_text":"b"}]}"#)
        #expect(message(ToolValidator.validate(name: "edit_file", input: input)) != nil)
    }

    @Test func theSchemaIsStrictAndClosedAtBothLevels() throws {
        #expect(AgentTools.strictToolNames.contains("edit_file"))
        let spec = try #require(AgentTools.specs.first { $0.name == "edit_file" })
        #expect(spec.inputSchema["additionalProperties"] == .bool(false))
        let items = try #require(spec.inputSchema["properties"]?["edits"]?["items"])
        #expect(items["additionalProperties"] == .bool(false))
        #expect(items["required"] == .array([.string("old_text"), .string("new_text"), .string("replace_all")]))
    }

    @Test func anEditFileCallCountsAsChangingTheProject() {
        let thread = AgentThread(model: "m", messages: [
            AgentMessage(role: .user, content: [.text("fix it")]),
            AgentMessage(role: .assistant, content: [.toolUse(id: "t1", name: "edit_file", input: nil, rawInput: "")]),
        ])
        #expect(thread.changedProject(from: 0))
    }
}
