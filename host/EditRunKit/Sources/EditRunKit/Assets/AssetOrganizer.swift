import Foundation

/// The Assets sheet's folder actions on a `ProjectAssetStore`: New Folder, Move to…, Rename… and Delete for a folder. Each
/// validates with `AssetPath` against what the project has now, then goes through the store, and answers with the new path
/// or a sentence for the user. Moving a folder or file onto a name that is taken, even one that differs only in case, is
/// refused rather than merged.
public struct AssetOrganizer: Sendable {
    private let store: ProjectAssetStore
    private let swiftFiles: [String]
    private let executableName: String?

    public init(store: ProjectAssetStore, swiftFiles: [String], executableName: String?) {
        self.store = store; self.swiftFiles = swiftFiles; self.executableName = executableName
    }

    /// Creates `<parent>/<name>` (or `<name>` at the root) and returns its path.
    public func createFolder(named name: String, in parent: String?) -> Result<String, ToolInputError> {
        guard !name.contains("/") else { return .failure(ToolInputError("A folder name can't contain \"/\".")) }
        let path = parent.map { "\($0)/\(name)" } ?? name
        let state = current()
        switch AssetPath.validateFolder(path, existingFiles: state.files, existingFolders: state.folders, swiftFiles: swiftFiles,
                                        executableName: executableName) {
        case .failure(let error): return .failure(error)
        case .success(let folder):
            if folder.isExisting { return .failure(ToolInputError("\"\(folder.path)\" already exists.")) }
            return run { try store.createFolder(folder.path); return folder.path }
        }
    }

    /// Moves the file or folder at `path` into `folder` (the root when nil), keeping its name.
    public func move(_ path: String, to folder: String?) -> Result<String, ToolInputError> {
        relocate(path, to: (folder.map { $0 + "/" } ?? "") + AssetTree.lastComponent(path))
    }

    /// Renames the file or folder at `path` in place.
    public func rename(_ path: String, to newName: String) -> Result<String, ToolInputError> {
        guard !newName.contains("/") else { return .failure(ToolInputError("A name can't contain \"/\".")) }
        let parent = AssetTree.parentPath(of: path).map { $0 + "/" } ?? ""
        return relocate(path, to: parent + newName)
    }

    /// Deletes the folder with everything in it. Returns how many files went.
    public func deleteFolder(_ path: String) -> Result<Int, ToolInputError> {
        let count = store.list().filter { $0.name.hasPrefix(path + "/") }.count
        return run { try store.deleteFolder(path); return count }
    }

    // MARK: Shared

    private func current() -> (files: [String], folders: [String]) {
        (store.list().map(\.name), store.folders())
    }

    private func relocate(_ path: String, to destination: String) -> Result<String, ToolInputError> {
        let state = current()
        let isFolder = state.folders.contains(path)
        guard isFolder || state.files.contains(path) else { return .failure(ToolInputError("There is no \"\(path)\" in the assets.")) }
        guard destination != path else { return .success(path) }
        if isFolder, destination.hasPrefix(path + "/") { return .failure(ToolInputError("Can't move \"\(path)\" into itself.")) }
        // What the item's own entries would collide with doesn't include the item itself, so a case-only rename passes.
        func isOther(_ entry: String) -> Bool { entry != path && !entry.hasPrefix(path + "/") }
        let files = state.files.filter(isOther), folders = state.folders.filter(isOther)
        let target: String
        if isFolder {
            switch AssetPath.validateFolder(destination, existingFiles: files, existingFolders: folders, swiftFiles: swiftFiles,
                                            executableName: executableName) {
            case .failure(let error): return .failure(error)
            case .success(let folder):
                if folder.isExisting { return .failure(ToolInputError("\"\(folder.path)\" already exists.")) }
                target = folder.path
            }
        } else {
            switch AssetPath.validate(destination, existingFiles: files, existingFolders: folders, swiftFiles: swiftFiles,
                                      executableName: executableName) {
            case .failure(let error): return .failure(error)
            case .success(let file):
                if file.isOverwrite { return .failure(ToolInputError("\"\(file.name)\" already exists.")) }
                target = file.name
            }
        }
        return run { try store.move(from: path, to: target); return target }
    }

    private func run<T>(_ work: () throws -> T) -> Result<T, ToolInputError> {
        do { return .success(try work()) } catch { return .failure(ToolInputError(error.localizedDescription)) }
    }
}

extension ProjectStore {
    /// The folder actions for a project's assets, with its Swift files and executable name for the collision checks.
    public func assetOrganizer(for id: UUID) throws -> AssetOrganizer {
        let project = try load(id)
        return AssetOrganizer(store: assetStore(for: id), swiftFiles: project.fileOrder,
                              executableName: ModuleName.derive(projectName: project.name, reserved: []))
    }
}
