import Testing
@testable import EditRunKit

@Suite struct AgentThreadContentTests {
    private let shot = AttachmentRef(name: "shot.png", kind: .image, bytes: 10)

    @Test func contentBecomesANewUserMessageAfterAnAssistantMessage() {
        let thread = AgentThread.new(model: "m")
            .appendingUserContent([.attachment(shot), .text("look")])
        #expect(thread.messages == [AgentMessage(role: .user, content: [.attachment(shot), .text("look")])])
    }

    @Test func contentJoinsATrailingUserMessageAfterItsToolResults() {
        var thread = AgentThread.new(model: "m")
        thread.messages = [
            AgentMessage(role: .user, content: [.text("go")]),
            AgentMessage(role: .assistant, content: [.toolUse(id: "t", name: "build", input: nil, rawInput: "{}")]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "t", text: "ok", isError: false)]),
        ]
        let next = thread.appendingUserContent([.attachment(shot), .text("more")])
        #expect(next.messages.count == 3)
        #expect(next.messages[2].content == [.toolResult(toolUseID: "t", text: "ok", isError: false),
                                             .attachment(shot), .text("more")])
    }

    @Test func appendingUserTextStillWorksAsBefore() {
        let thread = AgentThread.new(model: "m").appendingUserText("hi")
        #expect(thread.messages == [AgentMessage(role: .user, content: [.text("hi")])])
    }
}
