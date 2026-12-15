import EditRunKit
import Foundation

/// Serves the design guide's Markdown from the app bundle (`DesignGuide/<slug>.md`, a folder resource).
struct BundleDesignGuideProvider: DesignGuideProviding {
    let bundle: Bundle

    init(bundle: Bundle = .main) { self.bundle = bundle }

    func text(for slug: String) -> String? {
        // The catalog already limits slugs; this keeps the provider safe on its own.
        guard DesignGuideCatalog.topics.contains(where: { $0.slug == slug }),
              let url = bundle.url(forResource: slug, withExtension: "md", subdirectory: "DesignGuide")
        else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
