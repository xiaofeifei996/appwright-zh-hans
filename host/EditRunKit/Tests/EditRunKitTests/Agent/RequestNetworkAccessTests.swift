import Testing
import Foundation
@testable import EditRunKit

private func input(_ text: String) -> JSONValue { try! JSONValue.parse(text) }

private func request(_ result: Result<NetworkAccessRequest, ToolInputError>) -> NetworkAccessRequest? {
    if case .success(let r) = result { r } else { nil }
}

private func message(_ result: Result<NetworkAccessRequest, ToolInputError>) -> String? {
    if case .failure(let e) = result { e.message } else { nil }
}

@Suite struct RequestNetworkAccessTests {
    @Test func validInputIsNormalizedAndTrimmed() throws {
        let json = #"{"domain":" Komga.LOCAL:25600 ","reason":"  Read your comic library.  "}"#
        let parsed = try #require(request(RequestNetworkAccess.validate(input(json))))
        #expect(parsed.domain.value == "komga.local:25600")
        #expect(parsed.domain.isLocal)
        #expect(parsed.reason == "Read your comic library.")
    }

    @Test func aBadDomainIsRejectedWithAMessageForTheModel() {
        let json = #"{"domain":"https://api.example.com/v1","reason":"Weather."}"#
        #expect(message(RequestNetworkAccess.validate(input(json)))?.contains("scheme") == true)
    }

    @Test(arguments: [
        #"{"domain":"a.com"}"#, #"{"reason":"why"}"#, #"{"domain":"a.com","reason":"  "}"#,
        #"{"domain":"a.com","reason":"x","extra":1}"#, #"{"domain":3,"reason":"x"}"#, "[]",
    ])
    func malformedInputIsRejected(json: String) {
        #expect(message(RequestNetworkAccess.validate(input(json))) != nil)
    }

    @Test func aTruncatedInputIsRejected() {
        #expect(message(RequestNetworkAccess.validate(nil))?.contains("truncated") == true)
    }

    @Test func aTooLongReasonIsRejected() {
        let long = String(repeating: "a", count: RequestNetworkAccess.maxReasonLength + 1)
        #expect(message(RequestNetworkAccess.validate(input(#"{"domain":"a.com","reason":"\#(long)"}"#))) != nil)
    }

    @Test func theToolIsOfferedAfterAskUserWithAStrictSchema() throws {
        let spec = try #require(AgentTools.specs.first { $0.name == "request_network_access" })
        #expect(AgentTools.specs.last?.name == "request_network_access")
        #expect(spec.inputSchema["additionalProperties"] == .bool(false))
        #expect(AgentTools.toolNames.contains("request_network_access"))
        #expect(ToolValidator.validate(name: "request_network_access",
                                       input: input(#"{"domain":"api.open-meteo.com","reason":"Weather."}"#))
                == .success(.requestNetworkAccess(try #require(request(RequestNetworkAccess.validate(
                    input(#"{"domain":"api.open-meteo.com","reason":"Weather."}"#)))))))
    }

    @Test func theApprovalBatchIsOneAllowOrDenyQuestionCarryingTheDomainAndReason() throws {
        let asked = try #require(request(RequestNetworkAccess.validate(
            input(#"{"domain":"192.168.1.20","reason":"Read your comics."}"#))))
        let batch = RequestNetworkAccess.batch(toolUseID: "t1", request: asked)
        #expect(batch.toolUseID == "t1")
        #expect(batch.approval == NetworkApproval(domain: "192.168.1.20", reason: "Read your comics.", isLocal: true))
        #expect(batch.questions.count == 1)
        #expect(batch.questions[0].options == [RequestNetworkAccess.allow, RequestNetworkAccess.deny])
        #expect(!batch.questions[0].allowText)
    }

    @Test func allowApprovesAndEverythingElseDenies() throws {
        let asked = try #require(request(RequestNetworkAccess.validate(input(#"{"domain":"a.com","reason":"x"}"#))))
        let batch = RequestNetworkAccess.batch(toolUseID: "t1", request: asked)
        let id = batch.questions[0].id
        #expect(batch.isApproved(by: [AgentAnswer(questionID: id, choice: RequestNetworkAccess.allow)]))
        #expect(!batch.isApproved(by: [AgentAnswer(questionID: id, choice: RequestNetworkAccess.deny)]))
        #expect(!batch.isApproved(by: [AgentAnswer(questionID: id, youDecide: true)]))
        #expect(!batch.isApproved(by: []))
    }

    @Test func theResultsStartWithTheVerdictAndNameTheDomain() {
        let approved = RequestNetworkAccess.result(approved: true, domain: "a.com")
        let denied = RequestNetworkAccess.result(approved: false, domain: "a.com")
        #expect(approved.hasPrefix("approved") && approved.contains("a.com"))
        #expect(denied.hasPrefix("denied") && denied.contains("a.com"))
        #expect(denied.contains("without"))
        #expect(RequestNetworkAccess.alreadyApproved(domain: "a.com").hasPrefix("approved"))
    }

    @Test func aBatchWordsItsResultByKind() throws {
        let asked = try #require(request(RequestNetworkAccess.validate(input(#"{"domain":"a.com","reason":"x"}"#))))
        let batch = RequestNetworkAccess.batch(toolUseID: "t1", request: asked)
        let allow = [AgentAnswer(questionID: batch.questions[0].id, choice: RequestNetworkAccess.allow)]
        #expect(batch.resultText(for: allow) == RequestNetworkAccess.result(approved: true, domain: "a.com"))
        let plain = AgentQuestionBatch(toolUseID: "t2", questions: [AgentQuestion(id: "q", question: "?", options: [], allowText: true)])
        let answer = [AgentAnswer(questionID: "q", text: "hi")]
        #expect(plain.resultText(for: answer) == AskUser.result(for: plain.questions, answers: answer))
    }
}
