import Testing
@testable import EditRunKit

@Suite struct ToolValidatorPackageTests {
    private func validate(_ name: String, _ json: String) -> Result<ToolCall, ToolInputError> {
        ToolValidator.validate(name: name, input: try? JSONValue.parse(json))
    }

    @Test func addPackageTakesAUrlAndAnOptionalVersion() {
        #expect(validate("add_package", #"{"url":"https://github.com/o/k"}"#) == .success(.addPackage(url: "https://github.com/o/k", version: nil)))
        #expect(validate("add_package", #"{"url":" https://github.com/o/k ","version":"from: 1.2.0"}"#)
                == .success(.addPackage(url: "https://github.com/o/k", version: "from: 1.2.0")))
    }

    @Test func aBlankVersionMeansTheNewestRelease() {
        #expect(validate("add_package", #"{"url":"https://github.com/o/k","version":"  "}"#) == .success(.addPackage(url: "https://github.com/o/k", version: nil)))
    }

    @Test func addPackageNeedsANonBlankUrlAndNothingElse() {
        guard case .failure(let blank) = validate("add_package", #"{"url":" "}"#) else { Issue.record("accepted"); return }
        #expect(blank.message.contains("url"))
        guard case .failure(let missing) = validate("add_package", "{}") else { Issue.record("accepted"); return }
        #expect(missing.message.contains("url"))
        guard case .failure(let extra) = validate("add_package", #"{"url":"https://github.com/o/k","branch":"main"}"#) else { Issue.record("accepted"); return }
        #expect(extra.message.contains("branch"))
    }

    @Test func removePackageTakesAName() {
        #expect(validate("remove_package", #"{"name":"swift-algorithms"}"#) == .success(.removePackage(name: "swift-algorithms")))
        guard case .failure(let error) = validate("remove_package", #"{"name":""}"#) else { Issue.record("accepted"); return }
        #expect(error.message.contains("name"))
    }

    @Test func theUnknownToolMessageListsThePackageTools() {
        guard case .failure(let error) = validate("install_package", "{}") else { Issue.record("accepted"); return }
        #expect(error.message.contains("add_package") && error.message.contains("remove_package"))
    }
}
