import Foundation
import Testing
@testable import EditRunKit

@Suite struct AgentRunStepTests {
    private func parse(_ json: String) -> Result<[AgentRunStep], AgentRunStepError> {
        AgentRunSteps.parse(try? JSONValue.parse(json))
    }

    private func steps(_ json: String) throws -> [AgentRunStep] { try parse(json).get() }

    private func message(_ json: String) -> String? {
        if case .failure(let error) = parse(json) { return error.message }
        return nil
    }

    @Test func noStepsKeyMeansNoSteps() throws {
        #expect(try AgentRunSteps.parse(nil).get() == [])
    }

    @Test func eightStepsAreAcceptedAndNineRefused() throws {
        let one = #"{"op":"shot"}"#
        #expect(try steps("[" + Array(repeating: one, count: 8).joined(separator: ",") + "]").count == 8)
        let refused = try #require(message("[" + Array(repeating: one, count: 9).joined(separator: ",") + "]"))
        #expect(refused.contains("at most 8"))
    }

    @Test func waitIsBoundedTo2000Ms() throws {
        #expect(try steps(#"[{"op":"wait","ms":2000}]"#) == [.wait(ms: 2000)])
        #expect(message(#"[{"op":"wait","ms":2001}]"#) != nil)
        #expect(message(#"[{"op":"wait","ms":0}]"#) != nil)
        #expect(message(#"[{"op":"wait","ms":1.5}]"#) != nil)
    }

    @Test func tapNeedsALabel() throws {
        let refused = try #require(message(#"[{"op":"tap","id":3}]"#))
        #expect(refused.contains("label"))
        #expect(message(#"[{"op":"tap","id":3,"label":""}]"#) != nil)
    }

    @Test func tapNeedsAnIdInTheGuestsRange() throws {
        #expect(message(#"[{"op":"tap","label":"Add"}]"#) != nil)
        #expect(message(#"[{"op":"tap","id":400,"label":"Add"}]"#) != nil)
        #expect(message(#"[{"op":"tap","id":-1,"label":"Add"}]"#) != nil)
        #expect(try steps(#"[{"op":"tap","id":399,"label":"Add"}]"#) == [.tap(id: 399, label: "Add")])
    }

    @Test func scrollWithoutAnIdIsAccepted() throws {
        #expect(try steps(#"[{"op":"scroll","dir":"down"}]"#) == [.scroll(id: nil, label: nil, direction: .down)])
        #expect(message(#"[{"op":"scroll","dir":"left"}]"#) != nil)
    }

    @Test func typeClearDefaultsToFalse() throws {
        #expect(try steps(#"[{"op":"type","id":4,"text":"Juice"}]"#) == [.type(id: 4, label: nil, text: "Juice", clear: false)])
        #expect(try steps(#"[{"op":"type","id":4,"label":"New item","text":"Juice","clear":true}]"#)
            == [.type(id: 4, label: "New item", text: "Juice", clear: true)])
    }

    @Test func overlongTextAndLabelsAreRefused() {
        let text = String(repeating: "a", count: 501)
        #expect(message(#"[{"op":"type","id":4,"text":"\#(text)"}]"#) != nil)
        let label = String(repeating: "b", count: 81)
        #expect(message(#"[{"op":"tap","id":4,"label":"\#(label)"}]"#) != nil)
    }

    @Test func unknownOpsAndExtraKeysAreRefused() throws {
        #expect(try #require(message(#"[{"op":"swipe"}]"#)).contains("op"))
        #expect(try #require(message(#"[{"op":"back","id":2}]"#)).contains("\"id\""))
        #expect(message(#"{"op":"back"}"#) != nil)
        #expect(message(#"["back"]"#) != nil)
    }

    @Test func stepsEncodeToTheGuestsActJSON() throws {
        let all: [AgentRunStep] = [.tap(id: 3, label: "Add"), .scroll(id: nil, label: nil, direction: .up),
                                   .type(id: 5, label: "New item", text: "Juice \"x\"", clear: true), .back, .wait(ms: 500), .shot]
        let act = AgentRunSteps.actJSON(all)
        #expect(act.hasPrefix(#"[{"op":"tap","id":3,"label":"Add"},{"op":"scroll","dir":"up"},"#))
        #expect(try steps(act) == all)   // the guest reads back exactly what was sent
    }

    @Test func stepsRoundTripThroughCodable() throws {
        let all: [AgentRunStep] = [.tap(id: 3, label: "Add"), .scroll(id: 7, label: "List", direction: .down), .wait(ms: 20)]
        let data = try JSONEncoder().encode(all)
        #expect(try JSONDecoder().decode([AgentRunStep].self, from: data) == all)
    }
}
