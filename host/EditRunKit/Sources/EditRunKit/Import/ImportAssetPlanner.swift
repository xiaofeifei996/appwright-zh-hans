import Foundation

/// Decides which tree files become assets and under which names.
struct ImportAssetPlanner {
    struct Candidate {
        let path: String
        let size: Int
        /// The path under `Assets/` the file asks for.
        let desired: String
        /// True when the file sat under `Resources/` or `Assets/`, so its folders are kept when valid.
        let keepsFolders: Bool
    }

    struct Outcome {
        var files: [ImportPlan.File] = []
        var renames: [ImportReport.Rename] = []
        var skips: [ImportReport.Skip] = []
        var outsideResources = 0
    }

    let tree: ImportTree
    let limits: ImportMapper.Limits
    let sourceNames: [String]

    /// Limits and contents are checked in path order, files under `Resources/` or `Assets/` first so they claim the
    /// quota before loose files; then files that keep their folders are named first, so a kept path always wins over
    /// a flattened one.
    func plan(_ candidates: [Candidate]) -> Outcome {
        var outcome = Outcome()
        var admitted: [Candidate] = []
        var total = 0
        let ordered = candidates.filter(\.keepsFolders).sorted { $0.path < $1.path }
            + candidates.filter { !$0.keepsFolders }.sorted { $0.path < $1.path }
        for candidate in ordered {
            if let reason = problem(with: candidate, total: total) {
                outcome.skips.append(.init(path: candidate.path, reason: reason))
                continue
            }
            total += candidate.size
            admitted.append(candidate)
        }
        var flattened: [Candidate] = []
        for candidate in admitted {
            guard candidate.keepsFolders, let kept = validated(candidate.desired, accepted: outcome.files.map(\.name)) else {
                flattened.append(candidate)
                continue
            }
            outcome.files.append(.init(name: kept, path: candidate.path))
        }
        for candidate in flattened {
            let accepted = outcome.files.map(\.name)
            let topLevel = Set(accepted.map { ImportNames.collisionKey($0.split(separator: "/").first.map(String.init) ?? $0) })
            let original = ImportNames.lastComponent(candidate.desired)
            guard let sanitized = ImportNames.assetName(original),
                  let name = validated(ImportNames.unique([sanitized], taken: topLevel, maxLength: AssetName.maxLength),
                                       accepted: accepted) else {
                outcome.skips.append(.init(path: candidate.path, reason: .invalidName))
                continue
            }
            outcome.files.append(.init(name: name, path: candidate.path))
            if !candidate.keepsFolders { outcome.outsideResources += 1 }
            if candidate.keepsFolders || name != original { outcome.renames.append(.init(from: candidate.path, to: name)) }
        }
        return outcome
    }

    private func problem(with candidate: Candidate, total: Int) -> ImportReport.SkipReason? {
        if candidate.size > limits.fileBytes { return .tooLarge(limit: limits.fileBytes) }
        if total + candidate.size > limits.projectBytes { return .overQuota(limit: limits.projectBytes) }
        guard let data = try? tree.read(candidate.path) else { return .unreadable }
        let ext = AssetName.fileExtension(of: candidate.desired)
        guard MagicBytes.matches(extension: ext, prefix: data.prefix(MagicBytes.prefixLength)) else {
            return .wrongContents(expected: MagicBytes.expectation(extension: ext))
        }
        return nil
    }

    private func validated(_ path: String, accepted: [String]) -> String? {
        guard case .success(let valid) = AssetPath.validate(path, existingFiles: accepted, existingFolders: [],
                                                            swiftFiles: sourceNames, executableName: nil),
              !valid.isOverwrite else { return nil }
        return valid.name
    }
}
