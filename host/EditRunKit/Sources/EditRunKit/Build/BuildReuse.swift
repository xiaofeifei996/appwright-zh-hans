import CryptoKit
import Foundation

/// A fingerprint of everything that decides what the compiler would produce. Assets are deliberately not an input,
/// so changing only a data file leaves the digest alone and the build skips compiling.
public enum SourceDigest {
    /// SHA-256 over the salt and the files sorted by name. Names and contents are length-prefixed so no two
    /// different inputs can serialise to the same bytes.
    public static func compute(files: [(name: String, contents: Data)], salt: [String]) -> String {
        var hasher = SHA256()
        func feed(_ data: Data) {
            withUnsafeBytes(of: UInt64(data.count).bigEndian) { hasher.update(bufferPointer: $0) }
            hasher.update(data: data)
        }
        feed(Data(String(salt.count).utf8))
        for item in salt { feed(Data(item.utf8)) }
        for file in files.sorted(by: { $0.name < $1.name }) {
            feed(Data(file.name.utf8))
            feed(file.contents)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Decides whether a build can reuse the last linked executable instead of compiling.
public enum BuildReuse {
    public enum Decision: Equatable, Sendable {
        case compile
        case reuse(URL)
    }

    /// Reuses only when the last build succeeded from the same digest and its executable is still on disk. The path
    /// is project-relative; anything absolute or climbing out of the project is ignored.
    public static func decide(digest: String, last: LastBuild?, projectDirectory: URL,
                              executableExists: (URL) -> Bool) -> Decision {
        guard let last, last.succeeded, last.sourceDigest == digest, let path = last.executablePath,
              !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return .compile }
        let url = projectDirectory.appendingPathComponent(path)
        return executableExists(url) ? .reuse(url) : .compile
    }
}
