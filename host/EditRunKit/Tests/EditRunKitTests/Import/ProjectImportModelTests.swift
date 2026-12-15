import Testing
import Foundation
@testable import EditRunKit

/// A GitHub fetch that writes `files` under the work directory and returns them as the repo root.
private func fakeRepo(_ files: [String: String], origin: ProjectOrigin = ProjectOrigin(repo: "o/r", ref: "main",
                      sha: String(repeating: "a", count: 40), subdir: nil)) -> ProjectImportModel.FetchGitHub {
    { _, work in
        let root = work.appendingPathComponent("repo")
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return GitHubRepoFetch(root: root, origin: origin)
    }
}

/// Signals when a fetch starts, then holds it until the task is cancelled.
private final class HeldFetch: @unchecked Sendable {
    private var started: CheckedContinuation<Void, Never>?
    private var didStart = false
    private let lock = NSLock()

    var fetch: ProjectImportModel.FetchGitHub {
        { [self] _, work in
            try FileManager.default.createDirectory(at: work.appendingPathComponent("partial"), withIntermediateDirectories: true)
            try Data("half".utf8).write(to: work.appendingPathComponent("partial/a.swift"))
            signal()
            // A stream nobody finishes ends only when the task is cancelled.
            let (stream, _) = AsyncStream<Void>.makeStream()
            for await _ in stream {}
            try Task.checkCancellation()
            throw GitHubImportError.notFound(repo: "o/r", hasToken: false)
        }
    }

    private func signal() {
        lock.lock(); defer { lock.unlock() }
        didStart = true
        started?.resume(); started = nil
    }

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            lock.lock(); defer { lock.unlock() }
            if didStart { continuation.resume() } else { started = continuation }
        }
    }
}

@MainActor
@Suite struct ProjectImportModelTests {
    let fx: ImportFixture
    init() throws { fx = try ImportFixture(suite: "ProjectImportModelTests") }

    private func model(importer: ProjectImporter? = nil, gitHub: @escaping ProjectImportModel.FetchGitHub = fakeRepo([:]),
                       resolve: @escaping ProjectImportModel.ResolvePackages = { $0 },
                       busy: Set<UUID> = [], isBusy: (@MainActor (UUID) -> Bool)? = nil) -> ProjectImportModel {
        ProjectImportModel(importer: importer ?? fx.importer, fetchGitHub: gitHub, resolvePackages: resolve,
                           isAgentBusy: isBusy ?? { busy.contains($0) })
    }

    /// A Share Source export as a zip, with the fixture's bundle ID.
    private func shareSourceZip(name: String = "Weather") throws -> URL {
        let tree = ImportFixture.shareSourceTree(name: name)
        var zip = HostileZip()
        for file in tree.files { zip.add(.init(name: file.path, data: Array(try tree.read(file.path)))) }
        try FileManager.default.createDirectory(at: fx.base.appendingPathComponent("in"), withIntermediateDirectories: true)
        return try zip.write(in: fx.base.appendingPathComponent("in"), name: "\(name).zip")
    }

    /// The colliding local project.
    private func existingProject() throws -> Project {
        let tree = ImportFixture.shareSourceTree(name: "Mine")
        let staged = try fx.importer.stage(try fx.mapping(tree), from: tree)
        guard case .created(let project) = try fx.importer.commitNew(staged) else { throw ImportError.writeFailed("setup") }
        _ = try fx.store.replaceSources(of: project.id, with: [("Main.swift", "@main struct Mine {}")])
        return try fx.store.load(project.id)
    }

    // MARK: Zip

    @Test func aCleanShareSourceZipCreatesTheProjectWithNoReport() async throws {
        defer { fx.cleanUp() }
        let m = model()
        m.importZip(.success(try shareSourceZip()))
        await m.settle()
        guard case .finished(let project, let report) = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(report == nil)
        #expect(try fx.store.load(project.id).fileOrder == ["App.swift", "View.swift"])
        #expect(fx.stagingContents().isEmpty)
    }

    @Test func aPickedZipCopyInTmpIsDeletedOnceImported() async throws {
        defer { fx.cleanUp() }
        let zip = try shareSourceZip()
        #expect(PickedCopy.isOwned(zip, in: PickedCopy.systemOwnedFolders))
        let m = model()
        m.importZip(.success(zip))
        await m.settle()
        #expect(!FileManager.default.fileExists(atPath: zip.path))
    }

    @Test func aZipThatIsNotAProjectFailsWithItsMessage() async throws {
        defer { fx.cleanUp() }
        var zip = HostileZip()
        zip.file("../evil.swift")
        try FileManager.default.createDirectory(at: fx.base.appendingPathComponent("in"), withIntermediateDirectories: true)
        let m = model()
        m.importZip(.success(try zip.write(in: fx.base.appendingPathComponent("in"))))
        await m.settle()
        #expect(m.phase == .failed(ProjectZipError.unsafePath("../evil.swift").localizedDescription))
        #expect(try fx.store.list().projects.isEmpty)
        #expect(fx.stagingContents().isEmpty)
    }

    @Test func aBestEffortImportWithSkipsShowsItsReport() async throws {
        defer { fx.cleanUp() }
        let m = model(gitHub: fakeRepo(["App.swift": "@main struct A {}", "Main.storyboard": "<x/>"]))
        m.importGitHub("o/r")
        await m.settle()
        guard case .finished(let project, let report) = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(report?.skippedByKind[.interfaceBuilder] == 1)
        #expect(project.origin?.repo == "o/r")
        #expect(try fx.store.load(project.id).origin == project.origin)
    }

    // MARK: Collision

    @Test func aCollisionAsksAndCancelLeavesEverythingAsItWas() async throws {
        defer { fx.cleanUp() }
        let existing = try existingProject()
        let m = model()
        m.importZip(.success(try shareSourceZip()))
        await m.settle()
        #expect(m.phase == .needsChoice(existing: existing, refusal: nil))
        m.cancel()
        await m.settle()
        #expect(m.phase == .idle)
        #expect(try fx.store.list().projects.map(\.id) == [existing.id])
        #expect(fx.stagingContents().isEmpty)
    }

    @Test func replaceSwapsTheContentAndKeepsTheProject() async throws {
        defer { fx.cleanUp() }
        let existing = try existingProject()
        let m = model()
        m.importZip(.success(try shareSourceZip()))
        await m.settle()
        m.replace()
        await m.settle()
        guard case .finished(let project, nil) = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(project.id == existing.id && project.name == "Mine")
        #expect(try fx.store.load(existing.id).fileOrder == ["App.swift", "View.swift"])
        #expect(try fx.store.list().projects.count == 1)
        #expect(fx.stagingContents().isEmpty)
    }

    @Test func importAsCopyCreatesASecondProjectWithANewBundleID() async throws {
        defer { fx.cleanUp() }
        let existing = try existingProject()
        let m = model()
        m.importZip(.success(try shareSourceZip()))
        await m.settle()
        m.importAsCopy()
        await m.settle()
        guard case .finished(let project, _) = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(project.id != existing.id && project.bundleID != existing.bundleID)
        #expect(try fx.store.load(existing.id).bundleID == ImportFixture.bundleID)
        #expect(try fx.store.list().projects.count == 2)
    }

    @Test func replaceIsRefusedWhileTheTargetsAgentIsRunningButACopyStillWorks() async throws {
        defer { fx.cleanUp() }
        let existing = try existingProject()
        let before = try fx.store.load(existing.id)
        let m = model(busy: [existing.id])
        m.importZip(.success(try shareSourceZip()))
        await m.settle()
        m.replace()
        await m.settle()
        guard case .needsChoice(let target, let refusal?) = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(target == existing)
        #expect(refusal.message.contains("Stop the agent"))
        #expect(try fx.store.load(existing.id) == before)
        m.importAsCopy()
        await m.settle()
        guard case .finished = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(try fx.store.list().projects.count == 2)
    }

    @Test func aFailedReplaceSaysTheProjectWasPutBack() async throws {
        defer { fx.cleanUp() }
        _ = try existingProject()
        var importer = fx.importer
        importer.replaceStepHook = { if $0 == .assets { throw CocoaError(.fileWriteOutOfSpace) } }
        let m = model(importer: importer)
        m.importZip(.success(try shareSourceZip()))
        await m.settle()
        m.replace()
        await m.settle()
        guard case .failed(let message) = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(message.contains("put back"))
        #expect(fx.stagingContents().isEmpty)
    }

    // MARK: GitHub

    @Test func anInvalidGitHubInputFailsWithoutFetching() async {
        defer { fx.cleanUp() }
        let held = HeldFetch()
        let m = model(gitHub: held.fetch)
        m.importGitHub("not a repo")
        await m.settle()
        #expect(m.phase == .failed(GitHubImportInputError(text: "not a repo").localizedDescription))
        #expect(fx.stagingContents().isEmpty)
    }

    @Test func aGitHubErrorIsShownAsItsMessage() async {
        defer { fx.cleanUp() }
        let m = model(gitHub: { _, _ in throw GitHubImportError.notFound(repo: "o/r", hasToken: false) })
        m.importGitHub("o/r")
        await m.settle()
        #expect(m.phase == .failed(GitHubImportError.notFound(repo: "o/r", hasToken: false).localizedDescription))
        #expect(fx.stagingContents().isEmpty)
    }

    @Test func cancellingDuringAFetchLeavesNothingBehind() async throws {
        defer { fx.cleanUp() }
        let held = HeldFetch()
        let m = model(gitHub: held.fetch)
        m.importGitHub("o/r")
        #expect(m.phase == .fetching)
        await held.waitUntilStarted()
        m.cancel()
        await m.settle()
        #expect(m.phase == .idle)
        #expect(fx.stagingContents().isEmpty)
        #expect(try fx.store.list().projects.isEmpty)
    }

    @Test func packagesAreResolvedBeforeCommitAndTheirWarningsReported() async throws {
        defer { fx.cleanUp() }
        let m = model(gitHub: fakeRepo(["App.swift": "@main struct A {}"]), resolve: { staged in
            var report = staged.report
            report.warnings.append(.packageFailed(url: "https://github.com/o/p", reason: "gone"))
            return StagedImport(directory: staged.directory, project: staged.project, plan: staged.plan, report: report)
        })
        m.importGitHub("o/r")
        await m.settle()
        guard case .finished(_, let report?) = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(report.warnings == [.packageFailed(url: "https://github.com/o/p", reason: "gone")])
    }

    // MARK: Report text

    @Test func plainTextListsCountsRenamesSkipsAndWarnings() {
        var report = ImportReport()
        report.sourceCount = 3
        report.assetCount = 1
        report.packageCount = 0
        report.renames = [.init(from: "Sources/A/Model.swift", to: "A_Model.swift")]
        report.skips = [.init(path: "docs/big.png", reason: .invalidName)]
        report.skippedByKind = [.interfaceBuilder: 2]
        report.warnings = [.noEntryPoint]
        let text = report.plainText
        #expect(text.contains("3 Swift files, 1 asset, 0 packages"))
        #expect(text.contains("Sources/A/Model.swift → A_Model.swift"))
        #expect(text.contains("docs/big.png: its name can't be used in a project"))
        #expect(text.contains("Storyboards and XIBs: 2"))
        #expect(text.contains(ImportReport.Warning.noEntryPoint.text))
    }

    @Test func everyRefusedReplaceIsANewRefusal() async throws {
        defer { fx.cleanUp() }
        let existing = try existingProject()
        let m = model(busy: [existing.id])
        m.importZip(.success(try shareSourceZip()))
        await m.settle()
        m.replace()
        guard case .needsChoice(_, let first?) = m.phase else { Issue.record("\(m.phase)"); return }
        m.replace()
        guard case .needsChoice(_, let second?) = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(first != second && first.message == second.message)
    }

    @Test func startingAgainWhileAChoiceWaitsDropsTheWaitingStaging() async throws {
        defer { fx.cleanUp() }
        _ = try existingProject()
        let m = model(gitHub: fakeRepo(["App.swift": "@main struct A {}"]))
        m.importZip(.success(try shareSourceZip()))
        await m.settle()
        let waiting = fx.stagingContents()
        #expect(waiting.count == 1)
        m.importGitHub("o/r")
        await m.settle()
        guard case .finished = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(fx.stagingContents().isEmpty)
    }

    @Test func replaceIsRefusedWhenTheAgentStartsDuringPackageResolution() async throws {
        defer { fx.cleanUp() }
        let existing = try existingProject()
        let before = try fx.store.load(existing.id)
        final class Flag: @unchecked Sendable { var busy = false }
        let flag = Flag()
        let m = model(resolve: { flag.busy = true; return $0 }, isBusy: { _ in flag.busy })
        m.importZip(.success(try shareSourceZip()))
        await m.settle()
        m.replace()
        await m.settle()
        guard case .needsChoice(let target, let refusal?) = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(target == existing && refusal.message.contains("Stop the agent"))
        #expect(try fx.store.load(existing.id) == before)
        flag.busy = false
        m.importAsCopy()
        await m.settle()
        guard case .finished = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(fx.stagingContents().isEmpty)
    }
}
