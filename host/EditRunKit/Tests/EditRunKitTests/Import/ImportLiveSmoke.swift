import Testing
import Foundation
@testable import EditRunKit

/// Imports a real public repo over the network, end to end (fetch, map, stage, commit). Opt-in only:
/// `APPWRIGHT_LIVE_IMPORT=1 swift test --filter ImportLiveSmoke`. The repo is a small MIT-licensed SwiftUI app with an
/// Xcode project, asset catalogs, entitlements and SwiftPM pins; `APPWRIGHT_LIVE_IMPORT_REPO` picks another.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["APPWRIGHT_LIVE_IMPORT"] == "1"))
struct ImportLiveSmoke {
    static let repo = ProcessInfo.processInfo.environment["APPWRIGHT_LIVE_IMPORT_REPO"] ?? "alfianlosari/XCAAiAssistant"

    @MainActor
    @Test func aPublicRepoImportsAsAProject() async throws {
        let fx = try ImportFixture(suite: "ImportLiveSmoke")
        defer { fx.cleanUp() }
        let source = GitHubRepoSource(fetch: GuardedFetch(fetcher: URLSessionAssetFetcher(), resolver: SystemHostResolver()),
                                      token: nil)
        let model = ProjectImportModel(importer: fx.importer, fetchGitHub: { try await source.fetch($0, into: $1) },
                                       resolvePackages: { $0 }, isAgentBusy: { _ in false })
        model.importGitHub(Self.repo)
        await model.settle()
        guard case .finished(let project, let report) = model.phase else { Issue.record("\(model.phase)"); return }
        let origin = try #require(project.origin)
        #expect(origin.repo == Self.repo && origin.sha.count == 40)
        #expect(!project.fileOrder.isEmpty)
        #expect(project.fileOrder.allSatisfy { $0.hasSuffix(".swift") })
        #expect(try fx.store.load(project.id).fileOrder == project.fileOrder)
        #expect(fx.stagingContents().isEmpty)
        print("live import \(Self.repo)@\(origin.ref) \(origin.sha.prefix(7)): \(project.fileOrder) "
              + "report: \(report?.plainText.replacingOccurrences(of: "\n", with: " | ") ?? "clean")")
    }
}
