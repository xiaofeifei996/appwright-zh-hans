import Foundation

/// Size and count caps for package archives and projects.
public struct PackageLimits: Equatable, Sendable {
    public var compressedBytes: Int
    public var extractedBytes: Int
    public var entries: Int
    /// Files and bytes one target may ship as resources; they are copied into the app bundle.
    public var resourceFiles: Int
    public var resourceBytes: Int

    public init(compressedBytes: Int = 25 << 20, extractedBytes: Int = 150 << 20, entries: Int = 10_000,
                resourceFiles: Int = 2_000, resourceBytes: Int = 25 << 20) {
        self.compressedBytes = compressedBytes; self.extractedBytes = extractedBytes; self.entries = entries
        self.resourceFiles = resourceFiles; self.resourceBytes = resourceBytes
    }

    public static let standard = PackageLimits()
    /// Packages in one project's resolution, root and transitive.
    public static let maxPackages = 20
}

/// Why an archive was refused. Messages name the reason and never echo archive content beyond a path.
public enum PackageArchiveError: Error, Equatable, Sendable {
    case notGzip
    case unsupportedGzip(String)
    case truncated
    case corrupt(String)
    case tooLarge
    case tooManyEntries
    case badTar(String)
    case unsupportedTar(String)
    case unsafePath(String)
    case badLayout
    case io(String)

    public var message: String {
        switch self {
        case .notGzip: "The package download isn't a gzip archive."
        case .unsupportedGzip(let why): "The package archive uses an unsupported gzip feature (\(why))."
        case .truncated: "The package archive is cut short."
        case .corrupt(let why): "The package archive is corrupt (\(why))."
        case .tooLarge: "The package is too large (limit 25 MB compressed, 150 MB unpacked)."
        case .tooManyEntries: "The package has too many files (limit 10,000)."
        case .badTar(let why): "The package archive is malformed (\(why))."
        case .unsupportedTar(let why): "The package archive uses an unsupported tar feature (\(why))."
        case .unsafePath(let path): "The package archive contains an unsafe path (\(path))."
        case .badLayout: "The package archive doesn't have a single top-level folder."
        case .io(let detail): "Couldn't unpack the package: \(detail)"
        }
    }
}
