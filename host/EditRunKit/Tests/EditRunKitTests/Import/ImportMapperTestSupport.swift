import Foundation
@testable import EditRunKit

/// Builds in-memory trees for mapper tests.
enum TreeFixture {
    static func tree(_ files: [String: String]) -> ImportTree {
        .memory(files.mapValues { Data($0.utf8) })
    }

    static func manifestJSON(_ manifest: SharedProjectManifest) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try! encoder.encode(manifest), as: UTF8.self)
    }

    static func map(_ tree: ImportTree, name: String? = nil, fallback: String = "Archive",
                    limits: ImportMapper.Limits = .standard,
                    defaultSDKVersion: String = BuildSettings.legacySDKVersion) throws -> ImportMapping {
        try ImportMapper.map(tree, context: ImportContext(name: name, fallbackName: fallback, limits: limits,
                                                          defaultSDKVersion: defaultSDKVersion)).get()
    }

    static var pngData: Data { Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) }
}
