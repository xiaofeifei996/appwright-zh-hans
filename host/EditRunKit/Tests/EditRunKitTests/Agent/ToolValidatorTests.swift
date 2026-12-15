import Testing
import Foundation
@testable import EditRunKit

private func obj(_ text: String) -> JSONValue { try! JSONValue.parse(text) }

private func message(_ result: Result<ToolCall, ToolInputError>) -> String? {
    if case .failure(let e) = result { e.message } else { nil }
}

@Suite struct ToolValidatorTests {
    @Test func validCallsDecode() {
        #expect(ToolValidator.validate(name: "list_files", input: obj("{}")) == .success(.listFiles))
        #expect(ToolValidator.validate(name: "build", input: obj("{}")) == .success(.build))
        #expect(ToolValidator.validate(name: "read_file", input: obj(#"{"name":"A.swift"}"#)) == .success(.readFile(name: "A.swift")))
        #expect(ToolValidator.validate(name: "delete_file", input: obj(#"{"name":"A.swift"}"#)) == .success(.deleteFile(name: "A.swift")))
        #expect(ToolValidator.validate(name: "write_file", input: obj(#"{"name":"A_1.swift","contents":"x"}"#))
                == .success(.writeFile(name: "A_1.swift", contents: "x")))
    }

    @Test(arguments: ["../a.swift", "a/b.swift", "a.swift.txt", ".a.swift", "a b.swift", ".swift", "a.swift\n",
                      "é.swift", "a-b.swift", "", "A.SWIFT"])
    func rejectsBadFileNames(name: String) {
        let input = JSONValue.object(["name": .string(name)])
        // "a.swift.txt" is a legitimate asset name, so read_file accepts it; write_file stays Swift-only.
        if name != "a.swift.txt" { #expect(message(ToolValidator.validate(name: "read_file", input: input)) != nil) }
        let write = JSONValue.object(["name": .string(name), "contents": .string("")])
        #expect(message(ToolValidator.validate(name: "write_file", input: write)) != nil)
    }

    @Test func writeFileStaysSwiftOnly() {
        let write = JSONValue.object(["name": .string("a.txt"), "contents": .string("")])
        #expect(message(ToolValidator.validate(name: "write_file", input: write)) != nil)
    }

    @Test func readAndDeleteAcceptAssetNames() {
        #expect(ToolValidator.validate(name: "read_file", input: obj(#"{"name":"data.json"}"#)) == .success(.readFile(name: "data.json")))
        #expect(ToolValidator.validate(name: "delete_file", input: obj(#"{"name":"p-1.png"}"#)) == .success(.deleteFile(name: "p-1.png")))
        #expect(message(ToolValidator.validate(name: "read_file", input: obj(#"{"name":"x.exe"}"#))) != nil)
    }

    @Test func assetToolsAcceptPathsUpToFourLevels() {
        #expect(ToolValidator.validate(name: "write_asset", input: obj(#"{"name":"Sounds/click.caf","contents":"AA==","encoding":"base64"}"#))
                == .success(.writeAsset(name: "Sounds/click.caf", contents: "AA==", encoding: .base64)))
        #expect(ToolValidator.validate(name: "write_asset", input: obj(#"{"name":"fr.lproj/Localizable.strings","contents":""}"#))
                == .success(.writeAsset(name: "fr.lproj/Localizable.strings", contents: "", encoding: .text)))
        #expect(ToolValidator.validate(name: "read_file", input: obj(#"{"name":"a/b/c/d.json"}"#)) == .success(.readFile(name: "a/b/c/d.json")))
        #expect(ToolValidator.validate(name: "delete_file", input: obj(#"{"name":"Sounds/click.caf"}"#)) == .success(.deleteFile(name: "Sounds/click.caf")))
        #expect(ToolValidator.validate(name: "download_asset", input: obj(#"{"url":"https://example.com/a.png","name":"Images/a.png"}"#))
                == .success(.downloadAsset(url: "https://example.com/a.png", name: "Images/a.png")))
        #expect(ToolValidator.validate(name: "add_to_app", input: obj(#"{"attachment":"a.png","as":"Images/b.png"}"#))
                == .success(.addToApp(attachment: "a.png", as: "Images/b.png")))
        #expect(message(ToolValidator.validate(name: "grep_files", input: obj(#"{"pattern":"x","file":"Decks/deck.json"}"#))) == nil)
    }

    @Test func assetToolsRejectUnsafePaths() {
        for bad in ["../a.png", "a/../b.png", "/a.png", "a//b.png", ".hidden/a.png", "a/b/c/d/e.png", "a/b.exe", "Frameworks/a.png", "x.bundle/a.png"] {
            for tool in ["read_file", "delete_file"] {
                #expect(message(ToolValidator.validate(name: tool, input: obj(#"{"name":"\#(bad)"}"#))) != nil, "\(tool) \(bad)")
            }
            #expect(message(ToolValidator.validate(name: "write_asset", input: obj(#"{"name":"\#(bad)","contents":""}"#))) != nil, "\(bad)")
            #expect(message(ToolValidator.validate(name: "download_asset", input: obj(#"{"url":"https://example.com/a","name":"\#(bad)"}"#))) != nil, "\(bad)")
            #expect(message(ToolValidator.validate(name: "add_to_app", input: obj(#"{"attachment":"a.png","as":"\#(bad)"}"#))) != nil, "\(bad)")
        }
        // Swift files and attachments stay flat.
        #expect(message(ToolValidator.validate(name: "write_file", input: obj(#"{"name":"a/B.swift","contents":""}"#))) != nil)
        #expect(message(ToolValidator.validate(name: "view_attachment", input: obj(#"{"name":"a/b.png"}"#))) != nil)
        #expect(message(ToolValidator.validate(name: "add_to_app", input: obj(#"{"attachment":"a/b.png"}"#))) != nil)
    }

    @Test func writeAssetDecodesAndDefaultsToText() {
        #expect(ToolValidator.validate(name: "write_asset", input: obj(#"{"name":"d.json","contents":"{}"}"#))
                == .success(.writeAsset(name: "d.json", contents: "{}", encoding: .text)))
        #expect(ToolValidator.validate(name: "write_asset", input: obj(#"{"name":"p.png","contents":"AA==","encoding":"base64"}"#))
                == .success(.writeAsset(name: "p.png", contents: "AA==", encoding: .base64)))
    }

    @Test func writeAssetRejectsAnUnknownEncodingNameAndExtension() throws {
        let m = try #require(message(ToolValidator.validate(name: "write_asset",
                                                           input: obj(#"{"name":"d.json","contents":"","encoding":"hex"}"#))))
        #expect(m.contains("hex") && m.contains("text") && m.contains("base64"))
        #expect(message(ToolValidator.validate(name: "write_asset", input: obj(#"{"name":"d.exe","contents":""}"#))) != nil)
        #expect(message(ToolValidator.validate(name: "write_asset", input: obj(#"{"name":"../b.json","contents":""}"#))) != nil)
    }

    @Test func downloadAssetDecodesAUrlAndAName() {
        #expect(ToolValidator.validate(name: "download_asset", input: obj(#"{"url":"https://example.com/a.png","name":"a.png"}"#))
                == .success(.downloadAsset(url: "https://example.com/a.png", name: "a.png")))
        #expect(message(ToolValidator.validate(name: "download_asset", input: obj(#"{"url":"https://example.com/a.png","name":"a.exe"}"#))) != nil)
    }

    @Test func setAppIconDecodesASymbolAndATint() {
        #expect(ToolValidator.validate(name: "set_app_icon", input: obj(#"{"symbol":"star.fill","tint":"indigo"}"#))
                == .success(.setAppIcon(symbol: "star.fill", tint: .indigo, name: nil)))
    }

    @Test func setAppIconCarriesACleanedName() {
        #expect(ToolValidator.validate(name: "set_app_icon", input: obj(#"{"symbol":"star.fill","tint":"indigo","name":"  \"Habit Streak\" 🔥 "}"#))
                == .success(.setAppIcon(symbol: "star.fill", tint: .indigo, name: "Habit Streak")))
    }

    @Test func setAppIconRejectsANameThatCleansToNothing() {
        #expect(message(ToolValidator.validate(name: "set_app_icon", input: obj(#"{"symbol":"star.fill","tint":"indigo","name":" \"🔥\" "}"#))) != nil)
    }

    @Test func setAppIconRejectsATintOutsideThePaletteAndListsTheValidOnes() throws {
        let m = try #require(message(ToolValidator.validate(name: "set_app_icon",
                                                           input: obj(#"{"symbol":"star.fill","tint":"chartreuse"}"#))))
        #expect(m.contains("chartreuse"))
        for tint in AppTint.allCases { #expect(m.contains(tint.rawValue), "\(tint.rawValue) missing from the message") }
    }

    @Test(arguments: [#"{"tint":"blue"}"#, #"{"symbol":"star.fill"}"#, #"{}"#])
    func setAppIconNeedsBothKeys(input: String) {
        #expect(message(ToolValidator.validate(name: "set_app_icon", input: obj(input))) != nil)
    }

    @Test func missingRequiredKeyFails() {
        let m = message(ToolValidator.validate(name: "write_file", input: obj(#"{"name":"A.swift"}"#)))
        #expect(m?.contains("contents") == true)
    }

    @Test func extraKeyFails() {
        let m = message(ToolValidator.validate(name: "build", input: obj(#"{"force":true}"#)))
        #expect(m?.contains("force") == true)
    }

    @Test func wrongTypeFails() {
        let m = message(ToolValidator.validate(name: "read_file", input: obj(#"{"name":3}"#)))
        #expect(m?.contains("name") == true)
    }

    @Test func nonObjectInputFails() {
        #expect(message(ToolValidator.validate(name: "build", input: obj("[]"))) != nil)
    }

    @Test func nilInputSaysTheInputWasTruncated() {
        let m = message(ToolValidator.validate(name: "write_file", input: nil))
        #expect(m?.contains("truncated") == true)
    }

    @Test func unknownToolFails() {
        #expect(message(ToolValidator.validate(name: "rm_rf", input: obj("{}")))?.contains("rm_rf") == true)
    }

    @Test func specsAreStrictAndMatchTheValidator() {
        #expect(AgentTools.specs.map(\.name) == ["list_files", "read_file", "write_file", "edit_file", "delete_file", "build", "set_app_icon", "rename_app", "set_build_setting", "run", "design_guide", "apple_docs", "write_asset", "download_asset", "view_attachment", "add_to_app", "add_package", "remove_package", "read_page", "grep_files", "update_notes", "ask_user", "request_network_access"])
        for spec in AgentTools.specs {
            #expect(spec.inputSchema["additionalProperties"] == .bool(false))
            guard case .array(let required)? = spec.inputSchema["required"],
                  case .object(let props)? = spec.inputSchema["properties"] else {
                Issue.record("schema shape for \(spec.name)"); continue
            }
            // Every parameter is required except run's optional `seconds`, `screenshot` and `steps`, write_asset's `encoding` and set_app_icon's `name`, read_page's section, query and links, add_to_app's `as`, add_package's `version` and grep_files' `file`, `regex` and `max_results`.
            let optional: Set<String> = spec.name == "run" ? ["seconds", "screenshot", "steps"] : spec.name == "write_asset" ? ["encoding"] : spec.name == "set_app_icon" ? ["name"]
                : spec.name == "read_page" ? ["section", "query", "links"] : spec.name == "add_to_app" ? ["as"] : spec.name == "add_package" ? ["version"] : spec.name == "grep_files" ? ["file", "regex", "max_results"] : []
            #expect(required.compactMap(\.stringValue).sorted() == props.map(\.key).filter { !optional.contains($0) }.sorted())
        }
    }

    @Test func namesWithEmbeddedControlCharactersAreRejected() throws {
        let value = try JSONValue.parse(Data(#"{"name":"App.swift\u0000.bak"}"#.utf8))
        #expect(message(ToolValidator.validate(name: "delete_file", input: value)) != nil)
        for scalar in ["\\u0000", "\\u0007", "\\u001f", "\\u007f", "\\u200b"] {
            let v = try JSONValue.parse(Data(#"{"name":"A\#(scalar)B.swift"}"#.utf8))
            #expect(message(ToolValidator.validate(name: "read_file", input: v)) != nil, "accepted \(scalar)")
        }
    }
}

@Suite struct AskUserToolWiringTests {
    @Test func askUserIsOfferedWithAnArraySchema() throws {
        let spec = try #require(AgentTools.specs.first { $0.name == "ask_user" })
        #expect(spec.inputSchema["additionalProperties"] == .bool(false))
        #expect(spec.inputSchema["properties"]?["questions"]?["type"] == .string("array"))
        #expect(AgentTools.specs.map(\.name).prefix(5) == ["list_files", "read_file", "write_file", "edit_file", "delete_file"])
    }

    /// The API rejects count and size keywords on tool schemas ("For 'array' type, property 'maxItems' is not
    /// supported"), so the limits live in `AskUser.validate` and the field descriptions only.
    @Test func noToolSchemaUsesKeywordsTheAPIRejects() {
        let rejected: Set<String> = ["minItems", "maxItems", "uniqueItems", "minLength", "maxLength", "minimum", "maximum",
                                     "exclusiveMinimum", "exclusiveMaximum", "multipleOf", "pattern", "format",
                                     "minProperties", "maxProperties"]
        func offenders(in value: JSONValue) -> [String] {
            switch value {
            case .object(let members):
                return members.flatMap { member -> [String] in
                    // Under "properties" the keys are field names, not keywords.
                    if member.key == "properties", case .object(let fields) = member.value {
                        return fields.flatMap { offenders(in: $0.value) }
                    }
                    return (rejected.contains(member.key) ? [member.key] : []) + offenders(in: member.value)
                }
            case .array(let items): return items.flatMap(offenders(in:))
            default: return []
            }
        }
        for spec in AgentTools.specs {
            #expect(offenders(in: spec.inputSchema).isEmpty, "\(spec.name) uses \(offenders(in: spec.inputSchema))")
        }
    }

    @Test func askUserStatesItsLimitsInTheFieldDescriptions() {
        let questions = AskUser.spec.inputSchema["properties"]?["questions"]
        #expect(questions?["description"]?.stringValue?.contains("1–4 questions") == true)
        let options = questions?["items"]?["properties"]?["options"]
        #expect(options?["description"]?.stringValue?.contains("0–5 options") == true)
    }

    @Test func validatingAskUserGivesTheQuestions() {
        let json = #"{"questions":[{"id":"a","question":"Why?","options":["x"],"allow_text":false}]}"#
        #expect(ToolValidator.validate(name: "ask_user", input: obj(json))
                == .success(.askUser([AgentQuestion(id: "a", question: "Why?", options: ["x"], allowText: false)])))
    }

    @Test func invalidAskUserInputIsAToolInputError() {
        #expect(message(ToolValidator.validate(name: "ask_user", input: obj(#"{"questions":[]}"#))) != nil)
    }

    @Test func theUnknownToolMessageListsAskUser() {
        #expect(message(ToolValidator.validate(name: "rm_rf", input: obj("{}")))?.contains("ask_user") == true)
    }
}

@Suite struct RunToolValidatorTests {
    private func run(_ json: String) -> Result<ToolCall, ToolInputError> {
        ToolValidator.validate(name: "run", input: try! JSONValue.parse(json))
    }

    @Test func theRunSpecHasAnOptionalIntegerSeconds() throws {
        let spec = try #require(AgentTools.specs.first { $0.name == "run" })
        #expect(spec.inputSchema["properties"]?["seconds"]?["type"]?.stringValue == "integer")
        #expect(spec.inputSchema["required"] == .array([]))
    }

    @Test func missingSecondsDefaultsToFive() { #expect(run("{}") == .success(.run(seconds: 5))) }

    @Test func stepsReachTheCall() {
        #expect(run(#"{"seconds":3,"steps":[{"op":"tap","id":2,"label":"Add"},{"op":"shot"}]}"#)
            == .success(.run(seconds: 3, steps: [.tap(id: 2, label: "Add"), .shot])))
    }

    @Test func invalidStepsAreAToolErrorThatSaysWhy() {
        guard case .failure(let error) = run(#"{"steps":[{"op":"swipe"}]}"#) else { Issue.record("expected failure"); return }
        #expect(error.message.contains("op"))
        guard case .failure(let nine) = run(#"{"steps":[\#(Array(repeating: #"{"op":"back"}"#, count: 9).joined(separator: ","))]}"#)
        else { Issue.record("expected failure"); return }
        #expect(nine.message.contains("at most 8"))
    }

    @Test func theStepsSchemaIsAnArrayOfStepObjects() throws {
        let spec = try #require(AgentTools.specs.first { $0.name == "run" })
        let steps = try #require(spec.inputSchema["properties"]?["steps"])
        #expect(steps["type"]?.stringValue == "array")
        #expect(steps["items"]?["type"]?.stringValue == "object")
        #expect(steps["items"]?["required"] == .array([.string("op")]))
        #expect(steps["items"]?["properties"]?["op"]?["enum"] == .array(["tap", "scroll", "type", "back", "wait", "shot"].map { .string($0) }))
    }

    @Test(arguments: [(1, 2), (2, 2), (7, 7), (10, 10), (30, 30), (31, 30), (300, 30), (0, 2), (-4, 2)])
    func secondsAreClampedToTwoThroughThirty(given: Int, expected: Int) {
        #expect(run(#"{"seconds":\#(given)}"#) == .success(.run(seconds: expected)))
    }

    @Test(arguments: [#"{"seconds":"7"}"#, #"{"seconds":2.5}"#, #"{"seconds":true}"#, #"{"seconds":null}"#])
    func aNonIntegerSecondsIsAnError(input: String) {
        guard case .failure(let error) = run(input) else { Issue.record("expected failure"); return }
        #expect(error.message.contains("seconds"))
    }

    @Test(arguments: [#"{"seconds":5.7}"#, #"{"seconds":1e30}"#, #"{"seconds":-1e30}"#, #"{"seconds":99999999999999999999}"#,
                      #"{"seconds":1e400}"#, #"{"seconds":0.5}"#])
    func aNumberThatIsNotAnExactIntegerIsAnErrorNotATrapOrATruncation(input: String) {
        guard case .failure(let error) = run(input) else { Issue.record("expected failure for \(input)"); return }
        #expect(error.message.contains("seconds"))
    }

    @Test(arguments: [(#"{"seconds":6.0}"#, 6), (#"{"seconds":1e1}"#, 10), (#"{"seconds":4E0}"#, 4)])
    func anIntegralNumberInAnotherSpellingIsAccepted(input: String, expected: Int) {
        #expect(run(input) == .success(.run(seconds: expected)))
    }

    @Test func theRunSpecHasAnOptionalBooleanScreenshot() throws {
        let spec = try #require(AgentTools.specs.first { $0.name == "run" })
        #expect(spec.inputSchema["properties"]?["screenshot"]?["type"]?.stringValue == "boolean")
        #expect(spec.inputSchema["required"] == .array([]))
    }

    @Test func screenshotDefaultsToFalse() { #expect(run("{}") == .success(.run(seconds: 5, screenshot: false))) }

    @Test(arguments: [true, false])
    func screenshotParses(flag: Bool) {
        #expect(run(#"{"seconds":6,"screenshot":\#(flag)}"#) == .success(.run(seconds: 6, screenshot: flag)))
    }

    @Test(arguments: [#"{"screenshot":"true"}"#, #"{"screenshot":1}"#, #"{"screenshot":null}"#])
    func aNonBooleanScreenshotIsAnError(input: String) {
        guard case .failure(let error) = run(input) else { Issue.record("expected failure"); return }
        #expect(error.message.contains("screenshot"))
    }

    @Test func anUnknownKeyIsStillRejected() {
        guard case .failure = run(#"{"minutes":3}"#) else { Issue.record("expected failure"); return }
    }

    @Test func designGuideDecodesATopicAndListsTheTopicsInItsSpec() throws {
        #expect(ToolValidator.validate(name: "design_guide", input: obj(#"{"topic":"typography"}"#)) == .success(.designGuide(topic: "typography")))
        #expect(message(ToolValidator.validate(name: "design_guide", input: obj("{}")))?.contains("topic") == true)
        let spec = try #require(AgentTools.specs.first { $0.name == "design_guide" })
        for topic in DesignGuideCatalog.topics { #expect(spec.description.contains(topic.slug), "\(topic.slug) missing") }
    }

    @Test func appleDocsDecodesANormalisedPath() {
        #expect(ToolValidator.validate(name: "apple_docs", input: obj(#"{"path":"/documentation/swiftui/button.json"}"#))
                == .success(.appleDocs(path: "documentation/swiftui/button")))
    }

    @Test(arguments: ["documentation/../secret", "https://evil.example/documentation/x", "other/path", ""])
    func appleDocsRejectsBadPaths(path: String) {
        #expect(message(ToolValidator.validate(name: "apple_docs", input: .object(["path": .string(path)]))) != nil)
    }

    @Test func viewAttachmentDecodesAPlainName() {
        #expect(ToolValidator.validate(name: "view_attachment", input: obj(#"{"name":"shot.png"}"#))
                == .success(.viewAttachment(name: "shot.png")))
    }

    @Test func addToAppDecodesWithAndWithoutAs() {
        #expect(ToolValidator.validate(name: "add_to_app", input: obj(#"{"attachment":"a.json"}"#))
                == .success(.addToApp(attachment: "a.json", as: nil)))
        #expect(ToolValidator.validate(name: "add_to_app", input: obj(#"{"attachment":"a.json","as":"b.json"}"#))
                == .success(.addToApp(attachment: "a.json", as: "b.json")))
    }

    @Test(arguments: ["../x.png", "a/b.png", "", "a b.png", ".hidden"])
    func attachmentToolsRejectNamesThatAreNotPlain(name: String) {
        #expect(message(ToolValidator.validate(name: "view_attachment", input: .object(["name": .string(name)]))) != nil)
        #expect(message(ToolValidator.validate(name: "add_to_app", input: .object(["attachment": .string(name)]))) != nil)
    }

    @Test(arguments: ["../x.png", "a b.png", "x.exe", "x"])
    func addToAppRejectsABadAs(asName: String) {
        #expect(message(ToolValidator.validate(name: "add_to_app",
                                               input: .object(["attachment": .string("a.png"), "as": .string(asName)]))) != nil)
    }

    @Test func addToAppRequiresTheAttachmentKey() {
        #expect(message(ToolValidator.validate(name: "add_to_app", input: obj(#"{"as":"b.json"}"#))) != nil)
    }

    @Test func theAttachmentToolsAreOfferedAndStrict() throws {
        for name in ["view_attachment", "add_to_app"] {
            let spec = try #require(AgentTools.specs.first { $0.name == name })
            #expect(spec.inputSchema["additionalProperties"] == .bool(false))
        }
    }

    @Test func theToolSpecsAreUnchanged() throws {
        let url = try #require(Bundle.module.url(forResource: "tool-specs-golden", withExtension: "txt", subdirectory: "Fixtures"))
        let golden = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(golden.count == 14)
        for line in golden {
            let parts = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            let spec = try #require(AgentTools.specs(webSearch: true).first { $0.name == parts[0] })
            #expect(spec.description == parts[1])
            #expect(spec.inputSchema.serialized() == parts[2], "\(parts[0]) spec changed")
        }
    }
}
