import Foundation
import Observation

/// What the Packages sheet needs from the package manager. `PackageManager` is the real one; scenes use a fake.
public protocol PackagesManaging: Sendable {
    func list(imports: Set<String>) async throws -> [InstalledPackage]
    func add(url: String, version: String?, progress: @escaping @Sendable (PackageProgress) -> Void) async throws -> InstalledPackage
    func remove(name: String) async throws
    func update(progress: @escaping @Sendable (PackageProgress) -> Void) async throws -> [InstalledPackage]
}

extension PackageManager: PackagesManaging {}

/// State behind the Packages sheet: the project's packages, the one operation in flight (add, update or remove)
/// with its progress line, and the draft in the Add Package form.
@MainActor
@Observable
public final class PackagesModel {
    public enum Activity: Equatable {
        case idle
        case adding(String)
        case updating(String)
        case removing(String)
    }

    public private(set) var packages: [InstalledPackage] = []
    public private(set) var activity: Activity = .idle
    public private(set) var isLoading = false
    /// Why the last add, update or remove (or the list read) failed; cleared when the next one starts.
    public private(set) var error: String?
    public var draftURL = ""
    public var draftVersion = ""
    public var isShowingForm = false

    private let manager: any PackagesManaging
    private let imports: @MainActor () -> Set<String>
    private var task: Task<Void, Never>?
    private var isCancelling = false
    static let cancellingLine = "Cancelling…"

    public init(manager: any PackagesManaging, imports: @escaping @MainActor () -> Set<String>) {
        self.manager = manager; self.imports = imports
    }

    public var isBusy: Bool { activity != .idle }
    public var roots: [InstalledPackage] { packages.filter(\.isRoot) }
    public var dependencies: [InstalledPackage] { packages.filter { !$0.isRoot } }
    public var canSubmitDraft: Bool { !draftURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isBusy }

    /// The progress line shown beside the spinner; nil when nothing is running.
    public var progressLine: String? {
        switch activity {
        case .idle: nil
        case .adding(let line), .updating(let line), .removing(let line): line
        }
    }

    // MARK: Actions

    /// Re-reads the pins; also called when an agent request finishes, since it changes them behind the model's back.
    public func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do { packages = try await manager.list(imports: imports()) }
        catch { self.error = Self.message(for: error) }
    }

    public func openForm() {
        error = nil
        isShowingForm = true
    }

    /// Resolves and adds the drafted package. The form stays open and shows the error if it fails.
    public func startAdd() {
        guard canSubmitDraft else { return }
        let url = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = draftVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        error = nil
        activity = .adding(Self.line(for: .resolving))
        task = Task { [manager, weak self] in
            do {
                _ = try await manager.add(url: url, version: version.isEmpty ? nil : version,
                                          progress: { progress in Task { @MainActor in self?.progressed(progress, as: Activity.adding) } })
                await self?.addFinished(nil)
            } catch is CancellationError {
                await self?.addFinished(nil)
            } catch {
                await self?.addFinished(Self.message(for: error))
            }
        }
    }

    /// Closes the form and asks an add in flight to stop. The model stays busy until the manager has actually returned,
    /// so no second change starts on top of the first and the sheet never shows idle while packages are still moving.
    public func cancelForm() {
        if case .adding = activity {
            isCancelling = true
            activity = .adding(Self.cancellingLine)
            task?.cancel()
        }
        error = nil
        isShowingForm = false
    }

    public func remove(_ name: String) {
        guard !isBusy else { return }
        error = nil
        activity = .removing("Removing \(name)…")
        task = Task { [manager, weak self] in
            do { try await manager.remove(name: name); await self?.finished(nil) }
            catch { await self?.finished(Self.message(for: error)) }
        }
    }

    /// Re-resolves every package you added to the newest release its requirement allows.
    public func update() {
        guard !isBusy else { return }
        error = nil
        activity = .updating(Self.line(for: .resolving))
        task = Task { [manager, weak self] in
            do {
                _ = try await manager.update(progress: { progress in Task { @MainActor in self?.progressed(progress, as: Activity.updating) } })
                await self?.finished(nil)
            } catch is CancellationError {
                await self?.finished(nil)
            } catch {
                await self?.finished(Self.message(for: error))
            }
        }
    }

    /// Resolves when the operation in flight (if any) has returned.
    func waitUntilIdle() async { await task?.value }

    // MARK: Pieces

    private func progressed(_ progress: PackageProgress, as make: (String) -> Activity) {
        guard isBusy, !isCancelling else { return }
        activity = make(Self.line(for: progress))
    }

    private func addFinished(_ failure: String?) async {
        task = nil
        activity = .idle
        // A cancelled add isn't an error, and whatever it did before stopping shows in the list.
        if isCancelling { isCancelling = false; await refresh(); return }
        guard failure == nil else { error = failure; return }
        draftURL = ""; draftVersion = ""
        isShowingForm = false
        await refresh()
    }

    private func finished(_ failure: String?) async {
        task = nil
        activity = .idle
        error = failure
        await refresh()
    }

    static func line(for progress: PackageProgress) -> String {
        switch progress {
        case .resolving: "Finding the right versions…"
        case .downloading(let id): "Downloading \(id)…"
        case .checking(let id): "Checking \(id)…"
        }
    }

    static func message(for error: Error) -> String {
        if let known = error as? PackageManagerError { return known.message }
        return error.localizedDescription
    }

    /// Screenshot scenes only: puts the model in a state no real operation would hold still long enough to capture.
    public func seed(packages: [InstalledPackage], activity: Activity = .idle, error: String? = nil,
              draftURL: String = "", draftVersion: String = "", showsForm: Bool = false) {
        self.packages = packages; self.activity = activity; self.error = error
        self.draftURL = draftURL; self.draftVersion = draftVersion; isShowingForm = showsForm
    }
}
