import Foundation

extension ProjectToolExecutor {
    /// Text assets over this size are skipped: a search shouldn't read a huge data file.
    static let grepMaxAssetBytes = 1_048_576

    /// Runs the search on its own detached task so a slow pattern never occupies the caller's actor (the main actor,
    /// when an agent request drives the UI). Cancelling the caller cancels the search.
    func grep(_ query: GrepQuery) async throws -> ToolOutcome {
        let work = Task.detached(priority: .userInitiated) { try searchProject(query) }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private func searchProject(_ query: GrepQuery) throws -> ToolOutcome {
        let swiftFiles = try store.load(projectID).fileOrder.compactMap { name in
            (try? store.read(file: name, in: projectID)).map { GrepSource(name: name, text: $0) }
        }
        let textAssets = assets.list().filter { $0.kind.isText && $0.bytes <= Self.grepMaxAssetBytes }.compactMap { asset in
            (try? assets.read(name: asset.name, limit: Self.grepMaxAssetBytes))
                .flatMap { String(data: $0, encoding: .utf8) }
                .map { GrepSource(name: asset.name, text: $0) }
        }
        switch GrepFiles.search(query, in: swiftFiles + textAssets) {
        case .failure(let error): return ToolOutcome(text: error.message, isError: true)
        case .success(let result): return ToolOutcome(text: result.render(), isError: false)
        }
    }
}
