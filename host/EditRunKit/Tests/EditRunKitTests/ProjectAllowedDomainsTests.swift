import Testing
import Foundation
@testable import EditRunKit

private func makeStore() -> (ProjectStore, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("AllowedDomainsTests-\(UUID().uuidString)")
    return (ProjectStore(root: root, makeUUID: { UUID() }, now: { Date(timeIntervalSince1970: 1_000) }), root)
}

@Suite struct ProjectAllowedDomainsTests {
    @Test func manifestsWithoutApprovedDomainsDecodeAsEmpty() throws {
        let json = #"{"id":"ABCDEF01-0000-0000-0000-000000000000","name":"Old","displayName":"Old","bundleID":"b","fileOrder":["App.swift"]}"#
        let project = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
        #expect(project.allowedDomains.isEmpty)
    }

    @Test func approvedDomainsSurviveAReload() throws {
        let (store, _) = makeStore()
        let project = try store.create(name: "Comics")
        _ = try store.approveDomain("komga.local:25600", in: project.id)
        _ = try store.approveDomain("api.open-meteo.com", in: project.id)
        #expect(try store.load(project.id).allowedDomains == ["komga.local:25600", "api.open-meteo.com"])
    }

    @Test func approvingTheSameDomainTwiceKeepsOneEntry() throws {
        let (store, _) = makeStore()
        let project = try store.create(name: "Comics")
        _ = try store.approveDomain("a.com", in: project.id)
        _ = try store.approveDomain("a.com", in: project.id)
        #expect(try store.load(project.id).allowedDomains == ["a.com"])
    }

    @Test func removingADomainForgetsIt() throws {
        let (store, _) = makeStore()
        let project = try store.create(name: "Comics")
        _ = try store.approveDomain("a.com", in: project.id)
        _ = try store.approveDomain("b.com", in: project.id)
        _ = try store.removeDomain("a.com", from: project.id)
        #expect(try store.load(project.id).allowedDomains == ["b.com"])
    }

    @Test func domainsArePerProject() throws {
        let (store, _) = makeStore()
        let first = try store.create(name: "One")
        let second = try store.create(name: "Two")
        _ = try store.approveDomain("a.com", in: first.id)
        #expect(try store.load(second.id).allowedDomains.isEmpty)
    }

    @Test func theMessageForTheAgentListsApprovedDomains() {
        #expect(AgentChatMessage.approvedDomainsLine(for: []) == nil)
        #expect(AgentChatMessage.approvedDomainsLine(for: ["a.com", "komga.local:25600"])
                == "Approved domains: a.com, komga.local:25600")
        let message = AgentChatMessage.compose(prompt: "Go", files: ["App.swift"], userChanged: .none, approvedDomains: ["a.com"])
        #expect(message.contains("Approved domains: a.com"))
        #expect(!AgentChatMessage.compose(prompt: "Go", files: ["App.swift"], userChanged: .none).contains("Approved domains"))
    }
}
