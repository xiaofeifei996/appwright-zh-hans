import Testing
import Foundation
@testable import EditRunKit

@Suite struct JSONValueTests {
    @Test func roundTripsNestedObjectKeepingKeyOrder() throws {
        let text = #"{"z":1,"a":{"y":[true,null,"s"],"b":2.50},"m":[]}"#
        let value = try JSONValue.parse(Data(text.utf8))
        #expect(value.serialized() == text)
    }

    @Test func sortedKeysSerializationOrdersObjectsRecursively() throws {
        let value = try JSONValue.parse(Data(#"{"b":{"d":1,"c":2},"a":3}"#.utf8))
        #expect(value.serialized(sortedKeys: true) == #"{"a":3,"b":{"c":2,"d":1}}"#)
    }

    @Test func opaqueThinkingBlockEncodesBackIdentical() throws {
        let block = #"{"type":"thinking","thinking":"line1\nsays \"hi\" é ✓ 😀","signature":"EqQBCkYIBxgC=="}"#
        let canonical = try JSONValue.parse(Data(block.utf8)).serialized()
        let reparsed = try JSONValue.parse(Data(canonical.utf8))
        #expect(reparsed.serialized() == canonical)
        guard case .object(let members) = reparsed else { Issue.record("not an object"); return }
        #expect(members.map(\.key) == ["type", "thinking", "signature"])
        #expect(members[1].value == .string("line1\nsays \"hi\" é ✓ 😀"))
        #expect(members[2].value == .string("EqQBCkYIBxgC=="))
    }

    @Test func numbersKeepTheirLexeme() throws {
        let text = #"[1,1.0,-0.5,1e3]"#
        #expect(try JSONValue.parse(Data(text.utf8)).serialized() == text)
    }

    @Test func controlCharactersAreEscaped() {
        #expect(JSONValue.string("a\u{01}\t\"\\").serialized() == #""a\u0001\t\"\\""#)
    }

    @Test(arguments: ["", "{", #"{"a":}"#, "[1,]", #"{"a":1} x"#, #""\q""#, "nul"])
    func rejectsMalformedJSON(text: String) {
        #expect(throws: (any Error).self) { try JSONValue.parse(Data(text.utf8)) }
    }

    @Test func codableRoundTripPreservesValues() throws {
        let value: JSONValue = .object([.init(key: "k", value: .array([.int(1), .bool(false), .null, .string("x")]))])
        let data = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(JSONValue.self, from: data) == value)
    }

    @Test func escapedNULIsKeptNotTruncated() throws {
        let value = try JSONValue.parse(Data(#"{"name":"App.swift\u0000.bak"}"#.utf8))
        #expect(value["name"] == .string("App.swift\u{0}.bak"))
    }

    private func nested(_ depth: Int) -> String {
        String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
    }

    @Test func nestingAtTheLimitParsesAndBeyondItThrows() throws {
        _ = try JSONValue.parse(Data(nested(JSONValue.maxDepth).utf8))
        #expect(throws: JSONValue.ParseError.self) { try JSONValue.parse(Data(nested(JSONValue.maxDepth + 1).utf8)) }
    }

    @Test func absurdNestingThrowsInsteadOfCrashing() {
        #expect(throws: JSONValue.ParseError.self) { try JSONValue.parse(Data(nested(10_000).utf8)) }
        let objects = String(repeating: #"{"a":"#, count: 10_000) + "1" + String(repeating: "}", count: 10_000)
        #expect(throws: JSONValue.ParseError.self) { try JSONValue.parse(Data(objects.utf8)) }
    }

    @Test func oversizedInputThrows() {
        let big = "\"" + String(repeating: "a", count: JSONValue.maxInputBytes) + "\""
        #expect(throws: JSONValue.ParseError.self) { try JSONValue.parse(Data(big.utf8)) }
    }
}
