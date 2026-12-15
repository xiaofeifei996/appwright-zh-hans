import Foundation

extension ProjectImporter {
    /// Adds the plan's packages to the staged project, one at a time, through the anonymous package source. A package
    /// that fails is a report warning and the import goes on without it. Throws only when cancelled.
    public func resolvePackages(_ staged: StagedImport, source: any PackageSource, store packageStore: PackageSourceStore,
                                progress: @escaping @Sendable (PackageProgress) -> Void = { _ in }) async throws -> StagedImport {
        guard !staged.plan.packages.isEmpty else { return staged }
        let manager = PackageManager(projectDirectory: staged.directory, source: source, store: packageStore)
        var report = staged.report
        var added = 0
        for request in staged.plan.packages {
            try Task.checkCancellation()
            do {
                _ = try await manager.add(url: request.url, version: request.version, progress: progress)
                added += 1
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                report.warnings.append(.packageFailed(url: request.url, reason: PackageManagerError.describing(error).message))
            }
        }
        report.packageCount = added
        return StagedImport(directory: staged.directory, project: staged.project, plan: staged.plan, report: report)
    }
}
