import Testing
import Foundation
@testable import EditRunKit

@Suite struct GitHubImportInputTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let text: String
        let owner: String
        let repo: String
        let tree: [String]
        var testDescription: String { text }
    }

    @Test(arguments: [
        Case(text: "octo/cat", owner: "octo", repo: "cat", tree: []),
        Case(text: "  octo/cat  ", owner: "octo", repo: "cat", tree: []),
        Case(text: "github.com/octo/cat", owner: "octo", repo: "cat", tree: []),
        Case(text: "https://github.com/octo/cat", owner: "octo", repo: "cat", tree: []),
        Case(text: "https://www.github.com/octo/cat.git", owner: "octo", repo: "cat", tree: []),
        Case(text: "http://github.com/octo/cat/", owner: "octo", repo: "cat", tree: []),
        Case(text: "HTTPS://GitHub.com/Octo/My.Repo_1", owner: "Octo", repo: "My.Repo_1", tree: []),
        Case(text: "https://github.com/octo/cat/tree/main", owner: "octo", repo: "cat", tree: ["main"]),
        Case(text: "https://github.com/octo/cat/tree/feature/x/App", owner: "octo", repo: "cat", tree: ["feature", "x", "App"]),
        Case(text: "github.com/octo/cat/tree/v1.0/Sources/App/", owner: "octo", repo: "cat", tree: ["v1.0", "Sources", "App"]),
        Case(text: "https://github.com/octo/cat/tree/caf%C3%A9", owner: "octo", repo: "cat", tree: ["café"]),
        Case(text: "https://github.com/octo/cat?tab=readme-ov-file", owner: "octo", repo: "cat", tree: []),
        Case(text: "https://github.com/octo/cat#readme", owner: "octo", repo: "cat", tree: []),
        Case(text: "https://github.com/octo/cat/tree/main/App?plain=1#L10", owner: "octo", repo: "cat", tree: ["main", "App"]),
    ])
    func acceptsEveryForm(_ c: Case) throws {
        let input = try GitHubImportInput.parse(c.text).get()
        #expect(input == GitHubImportInput(owner: c.owner, repo: c.repo, treeSegments: c.tree))
    }

    @Test(arguments: [
        "", "octo", "octo/", "/cat", "octo/cat/extra", "https://gitlab.com/octo/cat", "https://github.com.evil.com/octo/cat",
        "https://evilgithub.com/octo/cat", "https://github.com/octo/cat/tree?x=1", "?x", "#readme",
        "https://github.com/octo/cat/blob/main/README.md", "https://github.com/octo/cat/tree", "https://github.com/octo/cat/tree/",
        "https://github.com/octo/cat/tree/main/../x", "https://github.com/octo/cat/tree/main/%2E%2E/x",
        "https://github.com/octo/cat/tree/a%2Fb", "https://github.com/-octo/cat", "https://github.com/octo/..",
        "https://github.com/oc to/cat", "https://user:pass@github.com/octo/cat", "https://github.com:8443/octo/cat",
        "ftp://github.com/octo/cat", "https://github.com/octo/cat/tree/main//x",
    ])
    func rejects(_ text: String) {
        #expect(throws: GitHubImportInputError.self) { try GitHubImportInput.parse(text).get() }
    }

    @Test func theRepoIDIsOwnerSlashRepo() throws {
        #expect(try GitHubImportInput.parse("https://github.com/Octo/Cat").get().repoID == "Octo/Cat")
    }
}
