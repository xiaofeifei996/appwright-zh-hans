import Foundation
import Testing
@testable import EditRunKit

private let kit = InstalledPackage(name: "Kit", url: "https://github.com/o/kit", tag: "1.0.0", license: nil, products: ["Kit"],
                                   usedProducts: [], modules: ["Kit"], isRoot: true, requirement: "from: 1.0.0")

/// A manager whose `add` waits at a gate, then honours cancellation, then answers `outcome`.
private final class FakeManager: PackagesManaging, @unchecked Sendable {
    let gate = TestGate()
    private let lock = NSLock()
    private var listed: [InstalledPackage] = []
    private var outcome: Result<InstalledPackage, Error> = .success(kit)

    func answer(_ outcome: Result<InstalledPackage, Error>) { lock.withLock { self.outcome = outcome } }

    func list(imports: Set<String>) async throws -> [InstalledPackage] { lock.withLock { listed } }

    func add(url: String, version: String?, progress: @escaping @Sendable (PackageProgress) -> Void) async throws -> InstalledPackage {
        await gate.pass()
        try Task.checkCancellation()
        let result = lock.withLock { outcome }
        if case .success(let package) = result { lock.withLock { listed = [package] } }
        return try result.get()
    }

    func remove(name: String) async throws {}
    func update(progress: @escaping @Sendable (PackageProgress) -> Void) async throws -> [InstalledPackage] { [] }
}

@MainActor @Suite struct PackagesModelTests {
    private func model(_ manager: FakeManager) -> PackagesModel {
        let model = PackagesModel(manager: manager, imports: { [] })
        model.draftURL = "https://github.com/o/kit"
        return model
    }

    @Test func cancellingTheFormKeepsTheAddBusyUntilTheManagerHasStopped() async {
        let manager = FakeManager()
        let model = model(manager)
        model.openForm()
        model.startAdd()
        await manager.gate.waitUntilArrived()

        model.cancelForm()
        #expect(model.isBusy, "the sheet looked idle while the add was still running")
        #expect(!model.isShowingForm)
        #expect(!model.canSubmitDraft, "a second add could start on top of the first")
        #expect(model.progressLine == "Cancelling…")

        await manager.gate.release()
        await model.waitUntilIdle()
        #expect(!model.isBusy)
        #expect(model.error == nil, "a cancelled add isn't an error")
        #expect(model.packages.isEmpty)
    }

    @Test func anAddThatSucceedsClearsTheDraftClosesTheFormAndListsTheNewPackage() async {
        let manager = FakeManager()
        await manager.gate.release()
        let model = model(manager)
        model.openForm()
        model.startAdd()
        await model.waitUntilIdle()
        #expect(model.packages == [kit])
        #expect(model.draftURL.isEmpty && !model.isShowingForm && model.error == nil)
    }

    @Test func anAddThatFailsKeepsTheFormOpenWithTheDraftAndTheReason() async {
        let manager = FakeManager()
        manager.answer(.failure(PackageManagerError("kit has no release.")))
        await manager.gate.release()
        let model = model(manager)
        model.openForm()
        model.startAdd()
        await model.waitUntilIdle()
        #expect(model.error == "kit has no release.")
        #expect(model.isShowingForm && model.draftURL == "https://github.com/o/kit" && !model.isBusy)
    }
}
