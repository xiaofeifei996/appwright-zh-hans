import Testing
@testable import EditRunKit

@Suite struct AgentThreadErrorTextTests {
    @Test func damagedChatMessageHidesParserDetailAndSaysWhatToDo() {
        let error = AgentThreadError.corrupt("not valid JSON: ParseError(message: \"unexpected end at 23\")")
        let text = error.errorDescription ?? ""
        #expect(!text.contains("ParseError"))
        #expect(!text.contains("JSON"))
        #expect(text.contains("new chat"))
    }

    @Test func outOfOrderChatMessageHidesInternalDetail() {
        let text = AgentThreadError.invalidStructure("message 4 breaks user/assistant alternation").errorDescription ?? ""
        #expect(!text.contains("alternation"))
    }

    @Test func detailIsKeptForDiagnostics() {
        #expect(AgentThreadError.corrupt("top level is not an object").diagnosticDetail.contains("top level is not an object"))
        #expect(AgentThreadError.unsupportedSchema(9).diagnosticDetail.contains("9"))
    }
}
