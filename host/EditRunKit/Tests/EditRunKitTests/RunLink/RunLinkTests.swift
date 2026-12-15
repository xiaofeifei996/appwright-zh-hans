import Testing
import Foundation
@testable import EditRunKit

@Suite struct RunLinkTests {
    @Test func buildsTheRunURL() {
        let id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
        #expect(RunLink.url(projectID: id).absoluteString == "appwright://run/6F9619FF-8B86-D011-B42D-00C04FC964FF")
    }

    @Test func roundTrips() {
        let id = UUID()
        #expect(RunLink.projectID(from: RunLink.url(projectID: id)) == id)
    }

    @Test func theHostAndPathAreCaseInsensitiveForTheHostOnly() {
        #expect(RunLink.projectID(from: URL(string: "APPWRIGHT://RUN/6F9619FF-8B86-D011-B42D-00C04FC964FF")!) != nil)
    }

    @Test(arguments: [
        "appwright://run",
        "appwright://run/",
        "appwright://run/not-a-uuid",
        "appwright://run/6F9619FF-8B86-D011-B42D-00C04FC964FF/extra",
        "appwright://agent/6F9619FF-8B86-D011-B42D-00C04FC964FF",
        "https://run/6F9619FF-8B86-D011-B42D-00C04FC964FF",
        "appwright:///run/6F9619FF-8B86-D011-B42D-00C04FC964FF",
    ])
    func foreignOrMalformedURLsReturnNil(raw: String) {
        #expect(RunLink.projectID(from: URL(string: raw)!) == nil)
    }

    @Test func anAgentLinkIsNotARunLinkAndViceVersa() {
        let id = UUID()
        #expect(RunLink.projectID(from: AgentDeepLink.url(projectID: id)) == nil)
        #expect(AgentDeepLink.projectID(from: RunLink.url(projectID: id)) == nil)
    }
}

@Suite struct RunLinkResolverTests {
    private let project = Project(id: UUID(), name: "Sketch", displayName: "Sketch", bundleID: "studio.blackpaw.sketch",
                                  fileOrder: ["App.swift"])

    private func resolver(installed: Set<String>) -> RunLinkResolver {
        RunLinkResolver(project: { [project] in $0 == project.id ? project : nil }, isInstalled: { installed.contains($0) })
    }

    @Test func anInstalledBuildLaunches() {
        #expect(resolver(installed: [project.bundleID]).outcome(for: project.id)
                == .launch(projectID: project.id, bundleID: project.bundleID))
    }

    @Test func aProjectWithoutAnInstalledBuildNeedsABuild() {
        #expect(resolver(installed: []).outcome(for: project.id) == .needsBuild(projectID: project.id))
    }

    @Test func aBuildInstalledForAnotherProjectDoesNotCount() {
        #expect(resolver(installed: ["studio.blackpaw.other"]).outcome(for: project.id) == .needsBuild(projectID: project.id))
    }

    @Test func aMissingProjectIsUnknownEvenIfABundleIsInstalled() {
        #expect(resolver(installed: [project.bundleID]).outcome(for: UUID()) == .unknown)
    }
}

@MainActor @Suite struct RunLinkRouterTests {
    private let id = UUID()

    private final class Recorder {
        var delivered: [UUID] = []
    }

    @Test func aRunLinkIsHandledAndOtherLinksFallThrough() {
        let router = RunLinkRouter()
        #expect(router.handle(RunLink.url(projectID: id)))
        #expect(!router.handle(AgentDeepLink.url(projectID: id)))
        #expect(!router.handle(URL(string: "appwright://certificate?cert=x")!))
    }

    @Test func aLinkBeforeTheRuntimeIsReadyWaitsAndIsDeliveredOnce() {
        let router = RunLinkRouter()
        let recorder = Recorder()
        _ = router.handle(RunLink.url(projectID: id))
        #expect(recorder.delivered.isEmpty)
        router.attach { recorder.delivered.append($0) }
        #expect(recorder.delivered == [id])
        router.attach { recorder.delivered.append($0) }
        #expect(recorder.delivered == [id])
    }

    @Test func aLinkAfterTheRuntimeIsReadyIsDeliveredAtOnce() {
        let router = RunLinkRouter()
        let recorder = Recorder()
        router.attach { recorder.delivered.append($0) }
        _ = router.handle(RunLink.url(projectID: id))
        router.open(projectID: id)
        #expect(recorder.delivered == [id, id])
    }

    @Test func onlyTheLatestWaitingLinkIsDelivered() {
        let router = RunLinkRouter()
        let recorder = Recorder()
        let other = UUID()
        _ = router.handle(RunLink.url(projectID: id))
        _ = router.handle(RunLink.url(projectID: other))
        router.attach { recorder.delivered.append($0) }
        #expect(recorder.delivered == [other])
    }

    @Test func aNoticeStaysUntilItIsCleared() {
        let router = RunLinkRouter()
        #expect(router.notice == nil)
        router.show(notice: RunLinkError.needsBuildMessage)
        #expect(router.notice == "Build this app first.")
        router.clearNotice()
        #expect(router.notice == nil)
    }

    @Test func aDetachedRouterQueuesAgain() {
        let router = RunLinkRouter()
        let recorder = Recorder()
        router.attach { recorder.delivered.append($0) }
        router.detach()
        router.open(projectID: id)
        #expect(recorder.delivered.isEmpty)
        router.attach { recorder.delivered.append($0) }
        #expect(recorder.delivered == [id])
    }
}
