import Foundation

/// Persisted manifest for one on-device project (`project.json`).
public struct Project: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var displayName: String
    public let bundleID: String
    public var fileOrder: [String]
    public var icon: AppIcon
    /// Names of the files in `Assets/`, in display order. The disk is the source of truth; `ProjectStore.load` reconciles.
    public var assetOrder: [String]
    /// True while `name` is still the placeholder derived from the agent's prompt, so the agent may replace it with a
    /// proper one. Cleared by any rename; manifests written before it existed decode as false, so their names are never touched.
    public var nameIsAutomatic: Bool
    /// Network domains (`host[:port]`, canonical) the user approved for this app, in approval order. Approval is
    /// consent, not enforcement. Manifests written before it existed decode as empty.
    public var allowedDomains: [String]
    /// The starter template the project was created from; nil for projects made before templates existed.
    public var template: ProjectTemplate?
    /// Compiler settings for the app module. Manifests written before they existed decode as the defaults.
    public var build: BuildSettings
    /// The GitHub repo the project was imported from; nil for projects made here or imported from a zip.
    public var origin: ProjectOrigin?

    public init(id: UUID, name: String, displayName: String, bundleID: String, fileOrder: [String],
                icon: AppIcon? = nil, assetOrder: [String] = [], nameIsAutomatic: Bool = false,
                allowedDomains: [String] = [], template: ProjectTemplate? = nil,
                build: BuildSettings = .default, origin: ProjectOrigin? = nil) {
        self.build = build
        self.origin = origin
        self.allowedDomains = allowedDomains
        self.template = template
        self.id = id
        self.name = name
        self.displayName = displayName
        self.bundleID = bundleID
        self.fileOrder = fileOrder
        self.icon = icon ?? .derived(from: name)
        self.assetOrder = assetOrder
        self.nameIsAutomatic = nameIsAutomatic
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, displayName, bundleID, fileOrder, icon, assetOrder, nameIsAutomatic, allowedDomains, template, build, origin
    }

    /// Manifests written before the home screen have no `icon`; derive one from the name.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let name = try c.decode(String.self, forKey: .name)
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  name: name,
                  displayName: try c.decode(String.self, forKey: .displayName),
                  bundleID: try c.decode(String.self, forKey: .bundleID),
                  fileOrder: try c.decode([String].self, forKey: .fileOrder),
                  icon: try c.decodeIfPresent(AppIcon.self, forKey: .icon),
                  assetOrder: try c.decodeIfPresent([String].self, forKey: .assetOrder) ?? [],
                  nameIsAutomatic: try c.decodeIfPresent(Bool.self, forKey: .nameIsAutomatic) ?? false,
                  allowedDomains: try c.decodeIfPresent([String].self, forKey: .allowedDomains) ?? [],
                  template: try c.decodeIfPresent(ProjectTemplate.self, forKey: .template),
                  build: try c.decodeIfPresent(BuildSettings.self, forKey: .build) ?? .default,
                  origin: try c.decodeIfPresent(ProjectOrigin.self, forKey: .origin))
    }
}

/// What `ProjectStore.list()` found in the projects folder.
public struct ProjectListing: Sendable {
    public let projects: [Project]
    /// Directories whose manifest is missing or corrupt.
    public let skipped: [URL]
    /// Set when the projects folder exists but couldn't be read. Never set for a folder that is simply absent.
    public let readError: (any Error)?
    /// The projects folder doesn't exist at all (as opposed to existing and being empty).
    public let isRootMissing: Bool

    public init(projects: [Project] = [], skipped: [URL] = [], readError: (any Error)? = nil,
                isRootMissing: Bool = false) {
        self.projects = projects
        self.skipped = skipped
        self.readError = readError
        self.isRootMissing = isRootMissing
    }
}

/// Result of the most recent build, stored in `last-build.json` (not part of the manifest).
public struct LastBuild: Codable, Equatable, Sendable {
    public let succeeded: Bool
    public let finishedAt: Date
    public let summary: String
    /// Fingerprint of the sources (and toolchain) that produced `executablePath`; set only after a successful link.
    public let sourceDigest: String?
    /// The linked executable kept for reuse, relative to the project folder (`.build/<Name>`).
    public let executablePath: String?

    public init(succeeded: Bool, finishedAt: Date, summary: String, sourceDigest: String? = nil, executablePath: String? = nil) {
        self.succeeded = succeeded
        self.finishedAt = finishedAt
        self.summary = summary
        self.sourceDigest = sourceDigest
        self.executablePath = executablePath
    }
}

public enum ProjectStoreError: Error, Equatable, LocalizedError {
    case emptyName
    case invalidFileName(String)
    case duplicateFileName(String)
    case fileNotFound(String)
    case projectNotFound(UUID)
    case invalidFileOrder

    public var errorDescription: String? {
        switch self {
        case .emptyName: "Name can't be empty."
        case .invalidFileName(let n): "“\(n)” isn't a valid file name. Use a plain name ending in .swift."
        case .duplicateFileName(let n): "A file named “\(n)” already exists."
        case .fileNotFound(let n): "No file named “\(n)”."
        case .projectNotFound: "Project not found."
        case .invalidFileOrder: "The new file order doesn't match the project's files."
        }
    }
}

/// A starter project: the files a new project begins with. Each is two to four idiomatic SwiftUI files.
public enum ProjectTemplate: String, Codable, CaseIterable, Sendable {
    case blank, list, timer, game

    public var name: String {
        switch self {
        case .blank: "Blank"
        case .list: "List"
        case .timer: "Timer"
        case .game: "Game"
        }
    }

    /// One line for the template picker.
    public var summary: String {
        switch self {
        case .blank: "A button and a counter, ready to rewrite."
        case .list: "A SwiftData list with add, edit and delete, and a detail screen."
        case .timer: "A countdown with start, pause and reset."
        case .game: "A SpriteKit game: tap the orbs and keep score."
        }
    }

    /// App.swift first; the order is the project's `fileOrder`.
    public var files: [(name: String, contents: String)] {
        switch self {
        case .blank: Self.blankFiles
        case .list: Self.listFiles
        case .timer: Self.timerFiles
        case .game: Self.gameFiles
        }
    }

    private static let blankFiles: [(name: String, contents: String)] = [
        ("App.swift", """
        import SwiftUI

        @main
        struct GuestApp: App {
            var body: some Scene {
                WindowGroup { ContentView() }
            }
        }

        """),
        ("ContentView.swift", """
        import SwiftUI

        struct ContentView: View {
            @State private var count = 0

            var body: some View {
                VStack(spacing: 16) {
                    Text("Hello, world!")
                    Button("Tapped \\(count) times") { count += 1 }
                }
                .padding()
            }
        }

        """),
    ]
}

/// Whether a name typed into a prompt could be accepted, so the UI can disable its confirm button
/// instead of showing an error after the fact. Uses the same rule as the store.
public enum NameDraft {
    public static func isSubmittable(_ draft: String) -> Bool {
        (try? ProjectStore.validName(draft)) != nil
    }
}
