#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-screenshot-e2e`): the run bar's screenshot button, end to end through the real launcher, the
/// stub guest's request files and the real chat sheet (`scripts/sim-screenshot-e2e.sh`).
///
/// Script: install a fake app and launch it on the stub runtime; take the run bar's action (`shootScreenForAgent`, the
/// button's own function). The app must come back to the project with the agent sheet up and the composer holding
/// exactly one ready image chip, `Screenshot.png`, with nothing sent. Committing the chip (what Send does first)
/// must leave the stub's fixed PNG in the project's `Attachments/`. Then the app is shown again, the stub guest
/// stops answering, and a second tap must show the error text and add no chip. Writes `Documents/screenshot-e2e/
/// screenshot-e2e.json` and finally `DONE`.
@MainActor
final class ScreenshotE2EScenario: ScriptedScenario {
    static let flag = "-screenshot-e2e"
    static let projectName = "Screenshot E2E"

    struct Result: Codable {
        var pass = false
        var reasons: [String] = []
        var device = UIDevice.current.model
        var osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        var chipNames: [String] = []
        var chipKinds: [String] = []
        var attachmentFiles: [String] = []
        var attachmentMatchesGuestPicture = false
        var requestsSent = 0
        var guestStillRunning = false
        var coverGoneAfterTap = false
        var errorAfterSilentGuest: String?
        var chipCountAfterSilentGuest = 0
    }

    let openProjectID: UUID? = nil
    var initialTab: RootTab? { .apps }

    private let store: ProjectStore
    private let documents: URL
    private let output: URL
    private let build: ProjectBuildModel
    private var latestDraft = AttachmentDraft()
    private var didRun = false

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> ScreenshotE2EScenario? {
        guard args.contains(flag) else { return nil }
        return ScreenshotE2EScenario(store: store, documents: documents, build: model)
    }

    private init(store: ProjectStore, documents: URL, build: ProjectBuildModel) {
        self.store = store
        self.documents = documents
        self.output = documents.appendingPathComponent("screenshot-e2e")
        self.build = build
        try? FileManager.default.removeItem(at: output)
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}
    func composerChanged(_ draft: AttachmentDraft) { latestDraft = draft }

    func driveHome(launcher: GuestLauncher, reload: @escaping @MainActor () -> Void) async {
        guard !didRun else { return }
        didRun = true
        // The launch's cover takes the Apps tab off screen, which cancels the caller's task.
        await Task { await run(launcher: launcher) }.value
    }

    // MARK: Script

    private func run(launcher: GuestLauncher) async {
        var result = Result()
        defer { finish(result) }
        try? await Task.sleep(for: UIDemo.settle)
        guard let stub = launcher.runtime as? StubGuestRuntime else {
            result.reasons.append("the stub runtime isn't installed"); return
        }
        for stale in store.list().projects where stale.name == Self.projectName {
            try? store.delete(stale.id)
        }
        guard let project = try? store.create(name: Self.projectName) else {
            result.reasons.append("couldn't create the project"); return
        }
        UIDemo.installFake(bundleId: project.bundleID, executable: "ShotApp", installer: GuestInstaller(root: documents))

        let record = await launcher.launchInstalled(bundleId: project.bundleID, projectID: project.id)
        await waitUntil { launcher.isCoverOnScreen }
        guard record.outcome == .launched, launcher.canShootScreen else {
            result.reasons.append("the app didn't launch (\(record.outcome.rawValue))"); return
        }

        // Tap 1: the guest answers; the chat opens with the picture attached.
        await launcher.shootScreenForAgent()
        await waitUntil { self.latestDraft.chips.count == 1 }
        result.coverGoneAfterTap = !launcher.isShowingGuest
        result.guestStillRunning = stub.liveGuestNumbers.count == 1
        result.chipNames = latestDraft.chips.map(\.name)
        result.chipKinds = latestDraft.chips.map { $0.staged?.kind.rawValue ?? "rejected" }
        result.requestsSent = chatRequestCount(project)
        if let error = launcher.shotError { result.reasons.append("the first tap failed: \(error)") }

        // What Send does first: commit the chips into the project's Attachments/.
        let attachments = store.attachmentStore(for: project.id)
        let refs = (try? attachments.commit(latestDraft.readyFiles)) ?? []
        result.attachmentFiles = refs.map(\.name)
        if let ref = refs.first, let saved = try? Data(contentsOf: attachments.directory.appendingPathComponent(ref.name)) {
            result.attachmentMatchesGuestPicture = saved == StubLaunchScript.stubShotPNG()
        }

        // Tap 2: the app is shown again but never answers; the capsule says so and nothing is added.
        stub.answersShots = false
        launcher.show()
        await waitUntil { launcher.isCoverOnScreen }
        let chipsBefore = latestDraft.chips.count
        await launcher.shootScreenForAgent()
        result.errorAfterSilentGuest = launcher.shotError
        result.chipCountAfterSilentGuest = latestDraft.chips.count - chipsBefore + 1
        try? await Task.sleep(for: .seconds(1))   // the capture folder and the screen settle for the script's capture
        result.reasons.append(contentsOf: Self.reasons(for: result))
        result.pass = result.reasons.isEmpty
        await mark("shot-error")
    }

    static func reasons(for r: Result) -> [String] {
        var out: [String] = []
        if r.chipNames != ["Screenshot.png"] { out.append("the composer should hold one chip named Screenshot.png, has \(r.chipNames)") }
        if r.chipKinds != ["image"] { out.append("the chip should be a ready image, is \(r.chipKinds)") }
        if r.requestsSent != 0 { out.append("the chat sent \(r.requestsSent) request(s); it must wait for Send") }
        if !r.coverGoneAfterTap { out.append("the app's cover should close when the chat opens") }
        if !r.guestStillRunning { out.append("the app should keep running behind the chat") }
        if r.attachmentFiles != ["Screenshot.png"] { out.append("Attachments/ should hold Screenshot.png, has \(r.attachmentFiles)") }
        if !r.attachmentMatchesGuestPicture { out.append("the attached file isn't the picture the guest wrote") }
        if r.errorAfterSilentGuest != GuestLauncher.shotFailedText { out.append("a silent guest should show the capture error, shows \(String(describing: r.errorAfterSilentGuest))") }
        if r.chipCountAfterSilentGuest != 1 { out.append("a failed capture must not add a chip") }
        return out
    }

    private func chatRequestCount(_ project: Project) -> Int {
        // The saved thread is the record of what was sent; a chat that was only opened has none.
        let thread = store.directory(project.id).appendingPathComponent("agent/thread.json")
        guard let data = try? Data(contentsOf: thread),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let requests = json["requests"] as? [Any] else { return 0 }
        return requests.count
    }

    // MARK: Waiting and recording

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func mark(_ name: String) async {
        FileManager.default.createFile(atPath: output.appendingPathComponent(name).path, contents: Data())
        try? await Task.sleep(for: .seconds(4))
    }

    private func finish(_ result: Result) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("screenshot-e2e.json")) }
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }
}
#endif
