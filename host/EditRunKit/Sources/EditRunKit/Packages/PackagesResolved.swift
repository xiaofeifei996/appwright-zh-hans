import Foundation

public enum PackagesResolvedError: Error, Equatable, Sendable {
    case damaged
    case newerVersion(Int)

    public var message: String {
        switch self {
        case .damaged: "Packages.resolved is damaged. Remove the packages and add them again."
        case .newerVersion(let v): "Packages.resolved is from a newer Appwright (format \(v))."
        }
    }
}

/// `<project>/Packages.resolved`: what the user asked for and the exact tag every package was pinned to. A build reads
/// only the pins; add, remove and update are what change them.
public struct PackagesResolved: Codable, Equatable, Sendable {
    public static let fileName = "Packages.resolved"
    static let currentVersion = 1

    public struct Requirement: Codable, Equatable, Sendable {
        public let url: String
        /// Tool syntax, e.g. `from: 1.2.0`.
        public let version: String
        public init(url: String, version: String) { self.url = url; self.version = version }
    }

    public struct Pin: Codable, Equatable, Sendable {
        public let url: String
        public let tag: String
        public let commit: String?
        /// Canonical URLs of the packages this one needs, so removal can drop what nothing reaches without the network.
        public let dependencies: [String]
        /// Products usable on the device.
        public let products: [String]

        public init(url: String, tag: String, commit: String?, dependencies: [String] = [], products: [String] = []) {
            self.url = url; self.tag = tag; self.commit = commit; self.dependencies = dependencies; self.products = products
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = try c.decode(String.self, forKey: .url)
            tag = try c.decode(String.self, forKey: .tag)
            commit = try c.decodeIfPresent(String.self, forKey: .commit)
            dependencies = try c.decodeIfPresent([String].self, forKey: .dependencies) ?? []
            products = try c.decodeIfPresent([String].self, forKey: .products) ?? []
        }
    }

    public private(set) var version = PackagesResolved.currentVersion
    public private(set) var requirements: [Requirement]
    public private(set) var pins: [Pin]

    public init(requirements: [Requirement] = [], pins: [Pin] = []) { self.requirements = requirements; self.pins = pins }

    public var isEmpty: Bool { requirements.isEmpty }

    public func pin(for url: String) -> Pin? { pins.first { $0.url == url } }
    public func requirement(for url: String) -> Requirement? { requirements.first { $0.url == url } }

    // MARK: Changes

    /// The result of resolving every root together: its pins replace all of the old ones, and `root` records `requirement`.
    public func absorbing(_ resolution: PackageResolution, root: String, requirement: VersionRequirement) -> PackagesResolved {
        var requirements = self.requirements.filter { $0.url != root }
        requirements.append(Requirement(url: root, version: requirement.syntax))
        let pins = resolution.pins.map {
            Pin(url: $0.identity.canonicalURL, tag: $0.tag.name, commit: $0.tag.commit,
                dependencies: $0.dependencies.map(\.canonicalURL), products: $0.products)
        }
        return PackagesResolved(requirements: requirements, pins: pins)
    }

    /// The same file with the pins of `resolution` in place of all the old ones; requirements are kept.
    public func absorbingPins(of resolution: PackageResolution) -> PackagesResolved {
        PackagesResolved(requirements: requirements, pins: resolution.pins.map {
            Pin(url: $0.identity.canonicalURL, tag: $0.tag.name, commit: $0.tag.commit,
                dependencies: $0.dependencies.map(\.canonicalURL), products: $0.products)
        })
    }

    /// The same file with `url`'s requirement set to `requirement` (added if new).
    public func absorbingRequirement(_ url: String, _ requirement: VersionRequirement) -> PackagesResolved {
        PackagesResolved(requirements: requirements.filter { $0.url != url } + [Requirement(url: url, version: requirement.syntax)], pins: pins)
    }

    /// Drops the root `url` and every pin no remaining root reaches. Does nothing for a URL that isn't a root.
    public func removing(_ url: String) -> PackagesResolved {
        guard requirements.contains(where: { $0.url == url }) else { return self }
        let remaining = requirements.filter { $0.url != url }
        var keep: [String] = []
        var queue = remaining.map(\.url)
        while !queue.isEmpty {
            let next = queue.removeFirst()
            guard !keep.contains(next), let pin = pin(for: next) else { continue }
            keep.append(next)
            queue += pin.dependencies
        }
        return PackagesResolved(requirements: remaining, pins: pins.filter { keep.contains($0.url) })
    }

    // MARK: Files

    public static func load(from projectDirectory: URL) throws -> PackagesResolved {
        let url = projectDirectory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return PackagesResolved() }
        guard let data = try? Data(contentsOf: url) else { throw PackagesResolvedError.damaged }
        struct Header: Decodable { let version: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { throw PackagesResolvedError.damaged }
        guard header.version <= currentVersion else { throw PackagesResolvedError.newerVersion(header.version) }
        guard let file = try? JSONDecoder().decode(PackagesResolved.self, from: data) else { throw PackagesResolvedError.damaged }
        return file
    }

    /// An empty set removes the file, so a project without packages looks exactly like one from before packages existed.
    public func save(to projectDirectory: URL) throws {
        let url = projectDirectory.appendingPathComponent(Self.fileName)
        guard !isEmpty else { try? FileManager.default.removeItem(at: url); return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
