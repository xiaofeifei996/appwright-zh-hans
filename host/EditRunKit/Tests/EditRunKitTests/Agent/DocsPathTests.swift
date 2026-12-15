import Testing
import Foundation
@testable import EditRunKit

struct DocsPathTests {
    @Test(arguments: [
        "documentation/swiftui/button",
        "design/human-interface-guidelines/buttons",
        "documentation/swiftui/button/init(_:action:)",
        "documentation/swiftui/view/padding(_:_:)",
    ])
    func acceptsGoodPaths(_ path: String) throws {
        #expect(try DocsPath.validate(path).get() == path)
    }

    @Test func trimsWhitespaceLeadingSlashAndJSONSuffix() throws {
        #expect(try DocsPath.validate("  /documentation/swiftui/list.json \n").get() == "documentation/swiftui/list")
    }

    @Test func lowercasesBeforeTheCheckBecauseDocCPathsAreLowercase() throws {
        #expect(try DocsPath.validate("documentation/SwiftUI/Button").get() == "documentation/swiftui/button")
        #expect(try DocsPath.validate("Design/Human-Interface-Guidelines/Buttons").get() == "design/human-interface-guidelines/buttons")
        #expect(throws: ToolInputError.self) { try DocsPath.validate("documentation/SwiftUI/../Button").get() }
    }

    @Test(arguments: [
        "documentation/../etc/passwd",
        "documentation/swiftui//button",
        "documentation/swiftui/button/",
        "https://evil.example/documentation/swiftui/button",
        "//evil.example/documentation/x",
        "tutorials/swiftui/button",
        "documentation",
        "documentation/",
        "documentation/swiftui/button?x=1",
        "documentation/swiftui/button#frag",
        "documentation/swiftui/bu tton",
        "",
    ])
    func rejectsBadPaths(_ path: String) {
        #expect(throws: ToolInputError.self) { try DocsPath.validate(path).get() }
    }

    @Test func rejectsOverlongPaths() throws {
        let prefix = "documentation/"
        let ok = prefix + String(repeating: "a", count: DocsPath.maxTailLength)
        #expect(try DocsPath.validate(ok).get() == ok)
        #expect(throws: ToolInputError.self) { try DocsPath.validate(ok + "a").get() }
    }

    @Test func urlAlwaysTargetsAppleDocsDataHost() throws {
        for path in ["documentation/swiftui/button", "design/human-interface-guidelines/buttons", "documentation/swiftui/view/padding(_:_:)"] {
            let url = DocsPath.url(for: try DocsPath.validate(path).get())
            #expect(url.scheme == "https")
            #expect(url.host == "developer.apple.com")
            #expect(url.path.hasPrefix("/tutorials/data/"))
            #expect(url.path.hasSuffix(".json"))
            #expect(url.query == nil && url.fragment == nil)
        }
    }
}
