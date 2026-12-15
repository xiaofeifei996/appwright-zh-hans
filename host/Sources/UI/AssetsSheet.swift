import EditRunKit
import ImageIO
import SwiftUI

/// What the Assets sheet can do to folders. Each answers with a sentence when it fails, nil when it worked.
struct AssetFolderActions {
    let create: (_ name: String, _ parent: String?) -> String?
    let move: (_ path: String, _ folder: String?) -> String?
    let rename: (_ path: String, _ name: String) -> String?
    let deleteFolder: (_ path: String) -> String?
}

/// The project's non-Swift files as a folder tree: name, size and, for images, a thumbnail. Folders open and close like
/// Files. Long-press a file or folder for Move to…, Rename… and Delete; a folder also offers New Folder. Swipe a file to
/// delete it. Deleting a file or a folder with files in it asks first. Add brings in a photo or file. Files the user
/// showed the agent in chat are listed apart: they are not part of the app. Every change is off while an agent request
/// runs, like every other file change.
struct AssetsSheet: View {
    let assets: [ProjectAsset]
    let folders: [String]
    let directory: URL
    let attachments: [AttachmentRef]
    let attachmentDirectory: URL
    let isLocked: Bool
    let onDelete: (String) -> Void
    let onDeleteAttachment: (String) -> Void
    /// Imports the picked files; returns what went wrong, one line per file, or nil.
    let onAdd: ([AttachmentStager.Staged]) -> String?
    let folderActions: AssetFolderActions

    fileprivate enum Deletion: Identifiable {
        case asset(String), attachment(String), folder(path: String, files: Int)
        var id: String {
            switch self {
            case .asset(let n): "a:\(n)"
            case .attachment(let n): "t:\(n)"
            case .folder(let path, _): "d:\(path)"
            }
        }
        var name: String {
            switch self {
            case .asset(let n), .attachment(let n): n
            case .folder(let path, _): path
            }
        }
        /// The last path component, for titles.
        var title: String { name.split(separator: "/").last.map(String.init) ?? name }
    }

    /// A name typed into an alert: a new folder inside `parent`, or the new name of the item at `path`.
    fileprivate enum NamePrompt: Identifiable {
        case newFolder(parent: String?), rename(path: String)
        var id: String {
            switch self { case .newFolder(let p): "n:\(p ?? "")"; case .rename(let p): "r:\(p)" }
        }
    }

    @State private var deletion: Deletion?
    @State private var addProblem: String?
    @State private var actionProblem: String?
    @State private var namePrompt: NamePrompt?
    @State private var nameText = ""
    @State private var moving: String?
    @State private var expanded: Set<String> = []
    @State private var stager = AttachmentStager(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent("asset-staging/\(UUID().uuidString)"))

    private var totalBytes: Int { assets.reduce(0) { $0 + $1.bytes } }
    private var attachmentBytes: Int { attachments.reduce(0) { $0 + $1.bytes } }
    private var tree: [AssetNode] { AssetTree.build(files: assets, folders: folders) }

    var body: some View {
        NavigationStack { listWithToolbar }
            .modifier(AssetsDialogs(sheet: self))
            .task { applyDemoState() }
    }

    private var listWithToolbar: some View {
        List {
            if !tree.isEmpty { assetsSection }
            if !attachments.isEmpty { attachmentsSection }
        }
        .overlay {
            if tree.isEmpty && attachments.isEmpty {
                ContentUnavailableView("No Assets", systemImage: "photo.on.rectangle",
                                       description: Text("Add images, data and other files, or let the agent add them."))
            }
        }
        .navigationTitle("Assets")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { SheetCloseButton() }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("New Folder", systemImage: "folder.badge.plus") { prompt(.newFolder(parent: nil)) }
                    .disabled(isLocked)
                AttachmentSourceMenu(maxSelection: 10, onPhotos: { add(await stager.stage(photos: $0, firstNumber: 1)) },
                                     onFiles: { add(await stager.stage(files: $0)) }) {
                    Label("Add", systemImage: "plus")
                }
                .disabled(isLocked)
            }
        }
    }

    /// The confirmation, alerts and Move to… sheet, in their own modifier so the body stays quick to type-check.
    private struct AssetsDialogs: ViewModifier {
        let sheet: AssetsSheet

        func body(content: Content) -> some View {
            content
                // An alert, not a dialog: from a sheet the dialog anchors to the grabber as a narrow popover that wraps badly at
                // accessibility text sizes, while an alert stays centred and keeps its width.
                .alert(sheet.deletionTitle, isPresented: sheet.isConfirmingDelete, presenting: sheet.deletion) { item in
                    Button("Cancel", role: .cancel) {}
                    Button(item.buttonTitle, role: .destructive) { sheet.confirmDeletion(item) }
                } message: { _ in
                    Text("This can't be undone.")
                }
                .alert("Couldn't add everything", isPresented: sheet.problemBinding(sheet.$addProblem)) {
                    Button("OK") {}
                } message: {
                    Text(sheet.addProblem ?? "")
                }
                .alert("Can't do that", isPresented: sheet.problemBinding(sheet.$actionProblem)) {
                    Button("OK") {}
                } message: {
                    Text(sheet.actionProblem ?? "")
                }
                .alert(sheet.namePrompt?.title ?? "", isPresented: sheet.namePromptBinding, presenting: sheet.namePrompt) { prompt in
                    TextField("Name", text: sheet.$nameText)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Cancel", role: .cancel) {}
                    Button(prompt.confirmTitle) { sheet.submit(prompt) }
                }
                .sheet(item: sheet.movingBinding) { item in
                    AssetFolderPicker(itemName: AssetTree.lastComponent(item.path),
                                      destinations: AssetTree.moveDestinations(for: item.path, files: sheet.assets, folders: sheet.folders),
                                      canMoveToRoot: AssetTree.canMoveToRoot(item.path)) { folder in
                        sheet.move(item.path, to: folder)
                    }
                }
        }
    }

    private func problemBinding(_ problem: Binding<String?>) -> Binding<Bool> {
        Binding(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } })
    }

    private var namePromptBinding: Binding<Bool> {
        Binding(get: { namePrompt != nil }, set: { if !$0 { namePrompt = nil } })
    }

    private var movingBinding: Binding<MovingItem?> {
        Binding(get: { moving.map(MovingItem.init) }, set: { moving = $0?.path })
    }

    private func confirmDeletion(_ item: Deletion) {
        guard !isLocked else { return }
        switch item {
        case .asset(let name): onDelete(name)
        case .attachment(let name): onDeleteAttachment(name)
        case .folder(let path, _): deleteFolder(path)
        }
    }

    private func move(_ path: String, to folder: String?) {
        guard !isLocked else { return }
        actionProblem = folderActions.move(path, folder)
        if actionProblem == nil { renameExpanded(path, to: folder.map { "\($0)/\(AssetTree.lastComponent(path))" } ?? AssetTree.lastComponent(path)) }
    }

    /// The one way a folder is deleted, so the lock check covers the confirmed and the empty-folder paths alike.
    private func deleteFolder(_ path: String) {
        guard !isLocked else { return }
        actionProblem = folderActions.deleteFolder(path)
        if actionProblem == nil { expanded = expanded.filter { $0 != path && !$0.hasPrefix(path + "/") } }
    }

    /// Keeps open folders open after a rename or move: the old path (and any open folder below it) becomes the new one.
    private func renameExpanded(_ old: String, to new: String) {
        expanded = Set(expanded.map { $0 == old ? new : $0.hasPrefix(old + "/") ? new + String($0.dropFirst(old.count)) : $0 })
    }

    private struct MovingItem: Identifiable {
        let path: String
        var id: String { path }
    }

    private var assetsSection: some View {
        Section {
            ForEach(tree) { node in
                AssetNodeView(node: node, directory: directory, isLocked: isLocked, expanded: $expanded,
                              canMove: { !AssetTree.moveDestinations(for: $0, files: assets, folders: folders).isEmpty || AssetTree.canMoveToRoot($0) },
                              onNewFolder: { prompt(.newFolder(parent: $0)) },
                              onMove: { moving = $0 },
                              onRename: { path in nameText = AssetTree.lastComponent(path); namePrompt = .rename(path: path) },
                              onDelete: { requestDeletion($0) })
            }
        } header: {
            Text("In the app")
        } footer: {
            Text("\(Self.count(assets.count)), \(AssetSize.label(totalBytes)). "
                 + "They are copied into the app, with their folders, so its code can load them with Bundle.main.")
        }
    }

    private var attachmentsSection: some View {
        Section {
            ForEach(attachments, id: \.name) { file in
                AssetRow(name: file.name, kind: file.kind, bytes: file.bytes,
                         url: attachmentDirectory.appendingPathComponent(file.name))
                    .deletable(isLocked: isLocked) { deletion = .attachment(file.name) }
            }
        } header: {
            Text("Attached in chat")
        } footer: {
            Text("\(Self.count(attachments.count)), \(AssetSize.label(attachmentBytes)). "
                 + "Only the agent sees these. Ask it to add one to the app to use it there.")
        }
    }

    private func add(_ staged: [AttachmentStager.Staged]) {
        addProblem = onAdd(staged)
    }

    private func prompt(_ prompt: NamePrompt) {
        if case .newFolder = prompt { nameText = "" }
        namePrompt = prompt
    }

    private func submit(_ prompt: NamePrompt) {
        guard !isLocked else { return }
        let name = nameText.trimmingCharacters(in: .whitespaces)
        switch prompt {
        case .newFolder(let parent):
            actionProblem = folderActions.create(name, parent)
            if actionProblem == nil, let parent { expanded.insert(parent) }
        case .rename(let path):
            actionProblem = folderActions.rename(path, name)
            if actionProblem == nil {
                let parent = AssetTree.parentPath(of: path)
                renameExpanded(path, to: parent.map { "\($0)/\(name)" } ?? name)
            }
        }
    }

    /// A file asks first. A folder asks only when it has files in it; an empty one goes at once.
    private func requestDeletion(_ node: AssetNode) {
        switch node {
        case .file(let asset): deletion = .asset(asset.name)
        case .folder(let path, _):
            if node.fileCount == 0 { deleteFolder(path) } else { deletion = .folder(path: path, files: node.fileCount) }
        }
    }

    private var deletionTitle: String {
        switch deletion {
        case .folder(_, let files)?: "Delete \u{201C}\(deletion?.title ?? "")\u{201D} and its \(Self.count(files))?"
        default: "Delete \(deletion?.title ?? "")?"
        }
    }

    private static func count(_ n: Int) -> String { n == 1 ? "1 file" : "\(n) files" }

    private var isConfirmingDelete: Binding<Bool> {
        Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } })
    }

    /// `-ui-demo assets-*` scenes open the sheet in the state a screenshot needs; menus can't be opened from outside.
    private func applyDemoState() {
        guard DebugLaunch.containsAny(of: ["assets-expanded", "assets-folder-menu", "assets-move", "assets-delete-folder"]) else { return }
        expanded = Set(tree.flatMap(\.folderPaths))
        if DebugLaunch.contains("assets-move") { moving = "Sounds/click.caf" }
        if DebugLaunch.contains("assets-delete-folder") { deletion = .folder(path: "Decks", files: tree.first { $0.path == "Decks" }?.fileCount ?? 0) }
    }
}

private extension AssetNode {
    var folderPaths: [String] {
        guard case .folder(let path, let children) = self else { return [] }
        return [path] + children.flatMap(\.folderPaths)
    }
}

private extension AssetsSheet.Deletion {
    var isAttachment: Bool { if case .attachment = self { true } else { false } }
    var buttonTitle: String {
        switch self {
        case .attachment: "Delete Attachment"
        case .asset: "Delete Asset"
        case .folder: "Delete Folder"
        }
    }
}

private extension AssetsSheet.NamePrompt {
    var title: String {
        switch self { case .newFolder: "New Folder"; case .rename: "Rename" }
    }
    var confirmTitle: String {
        switch self { case .newFolder: "Create"; case .rename: "Rename" }
    }
}

private extension View {
    /// Swipe and long-press delete, both off while the agent works.
    func deletable(isLocked: Bool, _ action: @escaping () -> Void) -> some View {
        swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash", role: .destructive, action: action).disabled(isLocked)
        }
        .contextMenu {
            Button("Delete", systemImage: "trash", role: .destructive, action: action).disabled(isLocked)
        }
    }
}

/// One folder or file of the tree. A folder is a disclosure group whose children are the same view, so the tree can nest.
private struct AssetNodeView: View {
    let node: AssetNode
    let directory: URL
    let isLocked: Bool
    @Binding var expanded: Set<String>
    let canMove: (String) -> Bool
    let onNewFolder: (String) -> Void
    let onMove: (String) -> Void
    let onRename: (String) -> Void
    let onDelete: (AssetNode) -> Void

    var body: some View {
        switch node {
        case .file(let asset):
            AssetRow(name: node.name, kind: asset.kind, bytes: asset.bytes, url: directory.appendingPathComponent(asset.name))
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("Delete", systemImage: "trash", role: .destructive) { onDelete(node) }.disabled(isLocked)
                }
                .contextMenu { menu }
        case .folder(let path, let children):
            DisclosureGroup(isExpanded: Binding(get: { expanded.contains(path) },
                                                set: { if $0 { expanded.insert(path) } else { expanded.remove(path) } })) {
                ForEach(children) { child in
                    AssetNodeView(node: child, directory: directory, isLocked: isLocked, expanded: $expanded, canMove: canMove,
                                  onNewFolder: onNewFolder, onMove: onMove, onRename: onRename, onDelete: onDelete)
                }
            } label: {
                FolderRow(name: node.name, fileCount: node.fileCount)
                    .contextMenu { menu }
                    #if DEBUG
                    .popover(isPresented: .constant(path == "Decks" && DebugLaunch.contains("assets-folder-menu")), arrowEdge: .top) {
                        standInMenu.presentationCompactAdaptation(.popover)
                    }
                    #endif
            }
        }
    }

    #if DEBUG
    /// Screenshots only (`-ui-demo assets-folder-menu`): a launch argument can't open the system context menu, so this
    /// popover shows the same actions to review their wording, icons and order. It is not the system menu's look.
    private var standInMenu: some View {
        VStack(alignment: .leading, spacing: 0) { menu.buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6) }
            .labelStyle(TrailingIconLabelStyle())
            .padding(.vertical, 8).padding(.horizontal, 16)
            .frame(minWidth: 220, alignment: .leading)
    }
    #endif

    @ViewBuilder private var menu: some View {
        if case .folder(let path, _) = node {
            Button("New Folder", systemImage: "folder.badge.plus") { onNewFolder(path) }.disabled(isLocked)
        }
        Button("Move to\u{2026}", systemImage: "folder") { onMove(node.path) }.disabled(isLocked || !canMove(node.path))
        Button("Rename\u{2026}", systemImage: "pencil") { onRename(node.path) }.disabled(isLocked)
        Button("Delete", systemImage: "trash", role: .destructive) { onDelete(node) }.disabled(isLocked)
    }
}

#if DEBUG
/// Title first, symbol at the trailing edge: how the system context menu lays out its items.
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 24) { configuration.title; Spacer(minLength: 0); configuration.icon }
    }
}
#endif

private struct FolderRow: View {
    let name: String
    let fileCount: Int
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            AssetTile(symbol: "folder.fill", tint: .blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body).lineLimit(typeSize.isAccessibilitySize ? 3 : 1).truncationMode(.middle)
                Text(fileCount == 1 ? "1 file" : fileCount == 0 ? "Empty" : "\(fileCount) files")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AssetRow: View {
    let name: String
    let kind: AssetKind
    let bytes: Int
    let url: URL
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            AssetThumbnail(kind: kind, url: url, bytes: bytes)
            VStack(alignment: .leading, spacing: 2) {
                // Names wrap at accessibility sizes: nested rows have little width left, and a name is what tells files apart.
                Text(name).font(.body).lineLimit(typeSize.isAccessibilitySize ? 3 : 1).truncationMode(.middle)
                Text("\(AssetSize.label(bytes)) · \(Self.kindLabel(kind))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func kindLabel(_ kind: AssetKind) -> String {
        switch kind {
        case .image: "Image"
        case .text: "Text"
        case .audio: "Audio"
        case .video: "Video"
        case .font: "Font"
        case .pdf: "PDF"
        case .model: "Core ML model"
        }
    }
}

/// The tile every row leads with: 44 pt at the default text size, growing with Dynamic Type up to `maxSide`, so the
/// symbol keeps its proportions beside large text instead of overflowing a fixed square.
private struct AssetTileMetrics: DynamicProperty {
    @ScaledMetric(relativeTo: .body) private var scaled = AssetThumbnail.side
    var side: CGFloat { min(scaled, AssetThumbnail.maxSide) }
    var glyph: CGFloat { side * 0.5 }
}

/// A rounded tile with a symbol on it: what a folder, or a file with no thumbnail, shows.
private struct AssetTile: View {
    let symbol: String
    let tint: Color
    private let metrics = AssetTileMetrics()

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary)
            Image(systemName: symbol).font(.system(size: metrics.glyph)).foregroundStyle(tint)
        }
        .frame(width: metrics.side, height: metrics.side)
        .accessibilityHidden(true)
    }
}

/// A real thumbnail for images, a symbol tile for everything else.
struct AssetThumbnail: View {
    static let side: CGFloat = 44
    static let maxSide: CGFloat = 72
    private let metrics = AssetTileMetrics()

    let kind: AssetKind
    let url: URL
    let bytes: Int
    @State private var image: CGImage?

    init(kind: AssetKind, url: URL, bytes: Int) { self.kind = kind; self.url = url; self.bytes = bytes }

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: UITraitCollection.current.displayScale)
                    .resizable().scaledToFill()
                    .frame(width: metrics.side, height: metrics.side)
                    .background(.quaternary)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                AssetTile(symbol: Self.symbol(kind), tint: .secondary)
            }
        }
        .task(id: AssetThumbnails.key(for: url, bytes: bytes)) {
            guard kind.isImage else { return }
            image = await AssetThumbnails.shared.thumbnail(for: url, bytes: bytes)
        }
    }

    static func symbol(_ kind: AssetKind) -> String {
        switch kind {
        case .image: "photo"
        case .text: "doc.text"
        case .audio: "waveform"
        case .video: "film"
        case .font: "textformat"
        case .pdf: "doc.richtext"
        case .model: "cube"
        }
    }
}

/// Thumbnails made with ImageIO off the main thread, cached per file name, size and modification date so a replaced
/// file isn't shown stale.
actor AssetThumbnails {
    static let shared = AssetThumbnails()
    private var cache: [String: CGImage] = [:]

    static func key(for url: URL, bytes: Int) -> String {
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(url.lastPathComponent)|\(bytes)|\(modified)"
    }

    func thumbnail(for url: URL, bytes: Int) async -> CGImage? {
        let key = Self.key(for: url, bytes: bytes)
        if let hit = cache[key] { return hit }
        let made = await Task.detached(priority: .utility) { Self.render(url) }.value
        if let made { cache[key] = made }
        return made
    }

    private static func render(_ url: URL) -> CGImage? {
        let scale = max(UITraitCollection.current.displayScale, 2)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: AssetThumbnail.maxSide * scale,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
