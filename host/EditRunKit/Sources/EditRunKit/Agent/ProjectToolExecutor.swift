import Foundation

public enum AgentBuildResult: Equatable, Sendable {
    case succeeded
    case failed([Diagnostic])
    /// The build couldn't run: another build is busy, a restart is required, and so on.
    case unavailable(String)
}

/// Compiles a project. The host adapts `BuildService` to this; tests use a fake.
public protocol AgentBuilding: Sendable {
    func build(projectID: UUID) async -> AgentBuildResult
    /// The build plus the package modules it compiled (reused ones aren't listed). Builders without packages keep the default.
    func buildReport(projectID: UUID) async -> AgentBuildReport
}

public struct AgentBuildReport: Equatable, Sendable {
    public let result: AgentBuildResult
    public let compiled: [CompiledPackage]
    public init(result: AgentBuildResult, compiled: [CompiledPackage] = []) { self.result = result; self.compiled = compiled }
}

extension AgentBuilding {
    public func buildReport(projectID: UUID) async -> AgentBuildReport { AgentBuildReport(result: await build(projectID: projectID)) }
}

public struct ToolOutcome: Equatable, Sendable {
    public enum Effect: Equatable, Sendable {
        case none
        /// `change` is how the write differs from the file it replaced (all added for a new file).
        case wroteFile(name: String, bytes: Int, change: LineChange)
        case deletedFile(name: String)
        /// `change` is set for text writes only.
        case wroteAsset(name: String, bytes: Int, change: LineChange?)
        case deletedAsset(name: String)
        case built(AgentBuildResult)
        /// `name` is set only when the app was actually renamed.
        case setIcon(AppIcon, name: String?)
        /// An attachment was copied into the assets as `asset`.
        case addedToApp(attachment: String, asset: String, bytes: Int)
        /// A package was added; `project` is every package of the project afterwards, dependencies included.
        case addedPackage(InstalledPackage, project: [InstalledPackage])
        case removedPackage(name: String, project: [InstalledPackage])
        /// The user asked for a rename and the app's name actually changed.
        case renamedApp(name: String)
        /// The project's notes were replaced (or cleared).
        case updatedNotes
    }
    public let text: String
    public let isError: Bool
    public let effect: Effect
    /// The image a `view_attachment` call shows; the runner stores the reference, and the bytes join the request.
    public let attachment: AttachmentRef?
    /// The package modules a `build` compiled; empty for every other tool and for a build that reused them all.
    public let compiledPackages: [CompiledPackage]
    public init(text: String, isError: Bool, effect: Effect = .none, attachment: AttachmentRef? = nil,
                compiledPackages: [CompiledPackage] = []) {
        self.text = text; self.isError = isError; self.effect = effect; self.attachment = attachment
        self.compiledPackages = compiledPackages
    }
}

/// Runs validated tool calls against one project. Failures become error results for the model, never throws.
public struct ProjectToolExecutor {
    let store: ProjectStore
    let projectID: UUID
    private let builder: any AgentBuilding
    private let isKnownSymbol: @Sendable (String) -> Bool
    private let packages: (any AgentPackageManaging)?

    /// `isKnownSymbol` says whether the device has an SF Symbol of that name (the host asks `UIImage`), so the agent
    /// can't set an icon the home screen would draw as a placeholder.
    public init(store: ProjectStore, projectID: UUID, builder: any AgentBuilding,
                isKnownSymbol: @escaping @Sendable (String) -> Bool, packages: (any AgentPackageManaging)? = nil) {
        self.store = store; self.projectID = projectID; self.builder = builder; self.isKnownSymbol = isKnownSymbol
        self.packages = packages
    }

    /// The project's `Assets/` folder, for the runner's downloads.
    public func assetStore() -> ProjectAssetStore { store.assetStore(for: projectID) }

    public func fileNames() -> [String] { (try? store.load(projectID).fileOrder) ?? [] }

    /// The executable's name in the built `.app`, which no top-level asset may share. The host adds a suffix when the
    /// derived name clashes with a framework, so the assembler checks the real name again at packaging time.
    public func executableName() -> String? {
        (try? store.load(projectID)).map { ModuleName.derive(projectName: $0.name, reserved: []) }
    }

    /// Checks an asset path against what the project has now: the path rules, reserved names and collisions.
    func validatedAssetPath(_ path: String, existing: [ProjectAsset]) throws -> Result<AssetName.Validated, ToolInputError> {
        AssetPath.validate(path, existingFiles: existing.map(\.name), existingFolders: assets.folders(),
                           swiftFiles: try store.load(projectID).fileOrder, executableName: executableName())
    }

    /// The network domains the user has approved for this project, read fresh each time so an approval saved during
    /// the request counts.
    public func approvedDomains() -> [String] { (try? store.load(projectID).allowedDomains) ?? [] }

    /// Every project file's name and contents, in `fileOrder`, for the run record.
    public func snapshot() -> [AgentRunRecord.File] {
        fileNames().compactMap { name in
            (try? store.read(file: name, in: projectID)).map { AgentRunRecord.File(name: name, contents: $0) }
        }
    }

    public func run(_ call: ToolCall) async -> ToolOutcome {
        do {
            switch call {
            case .listFiles:
                let names = try store.load(projectID).fileOrder
                return ToolOutcome(text: (names.isEmpty ? "(no files)" : names.joined(separator: "\n")) + "\n\n" + assetListing()
                                   + "\n\n" + (await packageListing()) + "\n\n" + attachmentListing(),
                                   isError: false)
            case .readFile(let name):
                if try store.load(projectID).fileOrder.contains(name) {
                    return ToolOutcome(text: try store.read(file: name, in: projectID), isError: false)
                }
                return try readAsset(name)
            case .writeFile(let name, let contents):
                return try write(name: name, contents: contents)
            case .editFile(let name, let edits):
                return try edit(name: name, edits: edits)
            case .deleteFile(let name):
                guard try store.load(projectID).fileOrder.contains(name) else { return try deleteAsset(name) }
                _ = try store.deleteFile(projectID, name: name)
                return ToolOutcome(text: "Deleted \(name).", isError: false, effect: .deletedFile(name: name))
            case .build:
                let report = await builder.buildReport(projectID: projectID)
                let outcome = Self.outcome(for: report.result, source: { [store, projectID] name in
                    try? store.read(file: name, in: projectID)
                })
                return ToolOutcome(text: outcome.text, isError: outcome.isError, effect: outcome.effect, compiledPackages: report.compiled)
            case .setAppIcon(let symbol, let tint, let name):
                guard isKnownSymbol(symbol) else {
                    return ToolOutcome(text: "\"\(symbol)\" is not an SF Symbol on this device. Pick another symbol name.", isError: true)
                }
                let icon = AppIcon(symbol: symbol, tint: tint)
                _ = try store.setIcon(projectID, icon)
                let renamed = try name.flatMap { try store.applyAgentName(projectID, $0) ? $0 : nil }
                let named = renamed.map { " Named the app \($0)." } ?? ""
                return ToolOutcome(text: "Set the app icon to \(symbol) in \(tint.rawValue)." + named, isError: false,
                                   effect: .setIcon(icon, name: renamed))
            case .renameApp(let name):
                guard try store.load(projectID).displayName != name else {
                    return ToolOutcome(text: "The app is already named \(name).", isError: false)
                }
                _ = try store.rename(projectID, to: name)
                return ToolOutcome(text: "Renamed to \(name).", isError: false, effect: .renamedApp(name: name))
            case .setBuildSetting(let key, let value):
                return try setBuildSetting(key, value)
            case .askUser:
                return ToolOutcome(text: "ask_user is handled by the runner.", isError: true)
            case .requestNetworkAccess:
                return ToolOutcome(text: "request_network_access is handled by the runner.", isError: true)
            case .run:
                return ToolOutcome(text: "run is handled by the runner.", isError: true)
            case .designGuide, .appleDocs:
                return ToolOutcome(text: "Design guidance is handled by the runner.", isError: true)
            case .writeAsset(let name, let contents, let encoding):
                return try writeAsset(name: name, contents: contents, encoding: encoding)
            case .downloadAsset:
                return ToolOutcome(text: "download_asset is handled by the runner.", isError: true)
            case .readPage, .webSearch:
                return ToolOutcome(text: "The web tools are handled by the runner.", isError: true)
            case .viewAttachment(let name):
                return try viewAttachment(name)
            case .addToApp(let attachment, let rename):
                return try addToApp(attachment: attachment, as: rename)
            case .addPackage(let url, let version):
                return await addPackage(url: url, version: version)
            case .removePackage(let name):
                return await removePackage(name: name)
            case .grepFiles(let query):
                return try await grep(query)
            case .updateNotes(let contents):
                try ProjectNotes(projectDir: store.directory(projectID)).write(contents)
                return ToolOutcome(text: contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Cleared the project notes."
                                   : "Saved the project notes (\(contents.utf8.count) bytes).", isError: false, effect: .updatedNotes)
            }
        } catch {
            return ToolOutcome(text: error.localizedDescription, isError: true)
        }
    }

    private func setBuildSetting(_ key: BuildSettings.Key, _ value: String) throws -> ToolOutcome {
        let current = try store.load(projectID).build
        if key == .strictConcurrency, current.swiftMode == .six {
            return ToolOutcome(text: "Swift 6 mode always uses Complete strict concurrency, so it can't be changed. Set swift_version to 5 first if that is what the project needs.", isError: true)
        }
        let updated: BuildSettings
        do { updated = try current.setting(key, to: value) } catch {
            return ToolOutcome(text: error.localizedDescription, isError: true)
        }
        let shown = updated.valueDescription(for: key)
        guard updated != current else { return ToolOutcome(text: "\(key.title) is already \(shown).", isError: false) }
        try store.setBuildSettings(projectID, updated)
        let removed = key == .customFlags ? current.customFlags.filter { !updated.customFlags.contains($0) } : []
        let removal = removed.isEmpty ? "" : " Removed \(removed.joined(separator: ", "))."
        return ToolOutcome(text: "\(key.title) is now \(shown).\(removal) The next build uses it.", isError: false)
    }

    private func write(name: String, contents: String) throws -> ToolOutcome {
        let bytes = contents.utf8.count
        let change: LineChange
        if try store.load(projectID).fileOrder.contains(name) {
            let old = try? store.read(file: name, in: projectID)
            try store.write(file: name, contents: contents, in: projectID)
            change = LineDiff.compute(old: old, new: contents)
        } else {
            _ = try store.addFile(projectID, name: name, contents: contents)
            change = LineDiff.compute(old: nil, new: contents)
        }
        return ToolOutcome(text: "Wrote \(name) (\(bytes) bytes).", isError: false,
                           effect: .wroteFile(name: name, bytes: bytes, change: change))
    }

    /// `edit_file`: the edits apply to the file's current text, all or nothing, and the result is reported exactly
    /// like a `write_file` of the edited text. A failed edit writes nothing.
    private func edit(name: String, edits: [FileEdit]) throws -> ToolOutcome {
        guard try store.load(projectID).fileOrder.contains(name) else {
            return ToolOutcome(text: "\(name) doesn't exist; use write_file to create it.", isError: true)
        }
        switch FileEdits.apply(edits, to: try store.read(file: name, in: projectID)) {
        case .failure(let error): return ToolOutcome(text: error.message + " \(name) is unchanged.", isError: true)
        case .success(let edited): return try write(name: name, contents: edited)
        }
    }

    // MARK: Assets

    var assets: ProjectAssetStore { store.assetStore(for: projectID) }
    var attachments: ProjectAttachmentStore { store.attachmentStore(for: projectID) }

    private func assetListing() -> String {
        let list = assets.list()
        guard !list.isEmpty else { return "Assets: (no assets)" }
        return "Assets:\n" + list.map { "- \($0.name) (\(AssetSize.label($0.bytes)))" }.joined(separator: "\n")
    }

    private func writeAsset(name: String, contents: String, encoding: AssetEncoding) throws -> ToolOutcome {
        let store = assets
        let existing = store.list()
        let validated: AssetName.Validated
        switch try validatedAssetPath(name, existing: existing) {
        case .failure(let error): return ToolOutcome(text: error.message, isError: true)
        case .success(let ok): validated = ok
        }
        let data: Data
        switch encoding {
        case .text: data = Data(contents.utf8)
        case .base64:
            guard let decoded = Data(base64Encoded: contents) else {
                return ToolOutcome(text: "contents isn't valid base64. Send the standard base64 alphabet with no line breaks, or use encoding text.", isError: true)
            }
            data = decoded
        }
        guard data.count <= AssetLimits.writeBytes else {
            return ToolOutcome(text: "Asset is \(data.count) bytes; write_asset accepts up to 1 MB per call.", isError: true)
        }
        let replaced = existing.first { $0.name == validated.name }?.bytes ?? 0
        guard store.totalBytes() - replaced + data.count <= AssetLimits.projectBytes else {
            return ToolOutcome(text: AssetDownloadError.projectFull.message, isError: true)
        }
        let change = encoding == .text ? textChange(replacing: existing.first { $0.name == validated.name },
                                                    in: store, new: contents) : nil
        try store.write(name: validated.name, data: data)
        return ToolOutcome(text: "Wrote \(validated.name) (\(AssetSize.label(data.count))).", isError: false,
                           effect: .wroteAsset(name: validated.name, bytes: data.count, change: change))
    }

    /// Largest old text asset worth reading in full to count a write's changed lines.
    private static let diffReadBytes = 4 << 20

    /// How a text write differs from the asset it replaces; a missing or non-text old asset counts as empty, and an
    /// old asset too large to read for the diff gives no counts. The old text is read in full: a truncated read
    /// would count the cut-off tail as removed and could split a UTF-8 character.
    private func textChange(replacing old: ProjectAsset?, in store: ProjectAssetStore, new: String) -> LineChange? {
        guard let old, old.kind.isText else { return LineDiff.compute(old: nil, new: new) }
        guard old.bytes <= Self.diffReadBytes,
              let data = try? store.read(name: old.name, limit: Self.diffReadBytes),
              let oldText = String(data: data, encoding: .utf8) else { return nil }
        return LineDiff.compute(old: oldText, new: new)
    }

    /// The asset at that path: an exact match, else one that differs only in case.
    private func findAsset(_ name: String) -> ProjectAsset? {
        let list = assets.list()
        return list.first { $0.name == name } ?? list.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    private func readAsset(_ name: String) throws -> ToolOutcome {
        guard let asset = findAsset(name) else { return missing(name) }
        guard asset.kind.isText else {
            return ToolOutcome(text: "\(asset.name) is a \(asset.kind.rawValue) file (\(AssetSize.label(asset.bytes))); read_file only reads text assets. "
                + "Load it from the app with Bundle.main instead.", isError: true)
        }
        let data = try assets.read(name: asset.name, limit: AssetLimits.textReadBytes)
        guard let text = TextSlice.text(from: data, totalBytes: asset.bytes, limit: AssetLimits.textReadBytes) else {
            return ToolOutcome(text: "\(asset.name) isn't valid UTF-8 text.", isError: true)
        }
        return ToolOutcome(text: text, isError: false)
    }

    private func deleteAsset(_ name: String) throws -> ToolOutcome {
        guard let asset = findAsset(name) else { return missing(name) }
        try assets.delete(name: asset.name)
        return ToolOutcome(text: "Deleted \(asset.name).", isError: false, effect: .deletedAsset(name: asset.name))
    }

    private func missing(_ name: String) -> ToolOutcome {
        ToolOutcome(text: "No file named \(name). Use list_files to see the project's files.", isError: true)
    }

    // MARK: Packages

    static let packagesUnavailable = "Swift packages aren't available here."

    /// The packages the app can import (the ones that were added, not what they pulled in), for `list_files`.
    private func packageListing() async -> String {
        guard let packages, let all = try? await packages.list(imports: []) else { return "Packages: (none)" }
        let roots = all.filter(\.isRoot)
        guard !roots.isEmpty else { return "Packages: (none)" }
        return "Packages:\n" + roots.map { package in
            "- \(package.name) \(package.tag)" + (package.license.map { " (\($0))" } ?? "")
                + ", products: \(package.products.joined(separator: ", "))"
                + (package.modules.isEmpty ? "" : ", import: \(package.modules.joined(separator: ", "))")
        }.joined(separator: "\n")
    }

    private func addPackage(url: String, version: String?) async -> ToolOutcome {
        guard let packages else { return ToolOutcome(text: Self.packagesUnavailable, isError: true) }
        do {
            let added = try await packages.add(url: url, version: version, progress: { _ in })
            let project = (try? await packages.list(imports: [])) ?? [added]
            var text = "Added \(added.name) \(added.tag)" + (added.license.map { " (\($0))" } ?? "") + "."
            text += " Products: \(added.products.joined(separator: ", "))."
            text += added.modules.isEmpty ? "" : " Use it with: " + added.modules.map { "import \($0)" }.joined(separator: "; ") + "."
            let pulledIn = project.filter { !$0.isRoot }
            if !pulledIn.isEmpty { text += " It also needs: " + pulledIn.map { "\($0.name) \($0.tag)" }.joined(separator: ", ") + "." }
            return ToolOutcome(text: text, isError: false, effect: .addedPackage(added, project: project))
        } catch {
            return ToolOutcome(text: "Couldn't add the package: " + PackageManagerError.describing(error).message, isError: true)
        }
    }

    private func removePackage(name: String) async -> ToolOutcome {
        guard let packages else { return ToolOutcome(text: Self.packagesUnavailable, isError: true) }
        do {
            try await packages.remove(name: name)
            let project = (try? await packages.list(imports: [])) ?? []
            return ToolOutcome(text: "Removed \(name). Code that imports it will no longer build.", isError: false,
                               effect: .removedPackage(name: name, project: project))
        } catch {
            return ToolOutcome(text: PackageManagerError.describing(error).message, isError: true)
        }
    }

    /// `source` reads a project file by name, for the failing lines a failed build shows.
    private static func outcome(for result: AgentBuildResult, source: @escaping (String) -> String?) -> ToolOutcome {
        switch result {
        case .succeeded:
            ToolOutcome(text: "Build succeeded.", isError: false, effect: .built(result))
        case .failed(let diagnostics):
            ToolOutcome(text: BuildFeedback.failure(diagnostics, source: source), isError: true, effect: .built(result))
        case .unavailable(let reason):
            ToolOutcome(text: "The build could not run: \(reason)", isError: true, effect: .built(result))
        }
    }
}
