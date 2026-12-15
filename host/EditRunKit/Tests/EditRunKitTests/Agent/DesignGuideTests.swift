import Testing
import Foundation
@testable import EditRunKit

private struct StubGuide: DesignGuideProviding {
    func text(for slug: String) -> String? { slug == "overview" ? "Be native." : nil }
}

struct DesignGuideTests {
    @Test func catalogHasTheSpecTopicsInOrder() {
        #expect(DesignGuideCatalog.topics.map(\.slug) == [
            "overview", "layout-spacing", "typography", "color-dark-mode", "navigation", "lists-forms",
            "controls", "sf-symbols", "feedback-empty-states", "accessibility", "motion",
        ])
        #expect(DesignGuideCatalog.topics.allSatisfy { !$0.title.isEmpty && !$0.oneLine.isEmpty })
    }

    @Test func knownTopicReturnsProviderText() {
        #expect(DesignGuideCatalog.read("overview", from: StubGuide()) == .success("Be native."))
    }

    @Test func unknownTopicListsAllSlugs() {
        guard case .failure(let error) = DesignGuideCatalog.read("bogus", from: StubGuide()) else { Issue.record("expected failure"); return }
        #expect(error.message.hasPrefix("Unknown topic \"bogus\". Topics: overview, layout-spacing,"))
        for topic in DesignGuideCatalog.topics { #expect(error.message.contains(topic.slug)) }
    }

    @Test func catalogTopicMissingFromProviderIsAnError() {
        guard case .failure(let error) = DesignGuideCatalog.read("typography", from: StubGuide()) else { Issue.record("expected failure"); return }
        #expect(error.message.contains("typography"))
    }
}
