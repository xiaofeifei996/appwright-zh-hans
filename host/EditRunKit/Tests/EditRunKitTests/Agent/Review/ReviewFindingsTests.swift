import Testing
@testable import EditRunKit

@Suite struct ReviewFindingsTests {
    private func parse(_ json: String) throws -> Result<[ReviewFinding], ToolInputError> {
        ReviewFindings.parse(try JSONValue.parse(json))
    }
    private func finding(_ severity: String = "high", line: Int = 42) -> String {
        #"{"severity":"\#(severity)","file":"A.swift","line":\#(line),"problem":"Crashes on empty list.","fix":"Guard the index."}"#
    }

    @Test func aValidPayloadParses() throws {
        let findings = try parse(#"{"findings":[\#(finding())]}"#).get()
        #expect(findings == [ReviewFinding(severity: .high, file: "A.swift", line: 42,
                                           problem: "Crashes on empty list.", fix: "Guard the index.")])
    }

    @Test func anEmptyArrayMeansTheCodeIsClean() throws {
        #expect(try parse(#"{"findings":[]}"#).get().isEmpty)
    }

    @Test func lineZeroMeansUnknown() throws {
        #expect(try parse(#"{"findings":[\#(finding(line: 0))]}"#).get().first?.line == nil)
    }

    @Test func aBadSeverityIsRejectedWithAMessageForTheModel() throws {
        guard case .failure(let error) = try parse(#"{"findings":[\#(finding("critical"))]}"#) else { Issue.record("accepted"); return }
        #expect(error.message.contains("severity"))
    }

    @Test(arguments: [
        #"{}"#, #"{"findings":"none"}"#,
        #"{"findings":[{"severity":"low","file":"A.swift","line":1,"problem":"x"}]}"#,
        #"{"findings":[{"severity":"low","file":"A.swift","line":1,"problem":"","fix":"y"}]}"#,
    ])
    func aMissingOrEmptyFieldIsRejected(json: String) throws {
        guard case .failure = try parse(json) else { Issue.record("accepted \(json)"); return }
    }

    @Test func moreThanEightFindingsKeepTheMostSevereEight() throws {
        let many = (0..<6).map { _ in finding("low") } + (0..<4).map { _ in finding("high") }
        let findings = try parse(#"{"findings":[\#(many.joined(separator: ","))]}"#).get()
        #expect(findings.count == ReviewFindings.maxFindings && ReviewFindings.maxFindings == 8)
        #expect(findings.prefix(4).allSatisfy { $0.severity == .high })
    }

    @Test func missingInputIsAnError() {
        guard case .failure = ReviewFindings.parse(nil) else { Issue.record("accepted nil"); return }
    }
}
