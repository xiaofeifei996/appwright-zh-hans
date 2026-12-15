import Foundation
import Testing
@testable import EditRunKit

private let listJSON = Data(#"["a","b","c"]"#.utf8)
private let shot = AttachmentRef(name: "shot.png", kind: .image, bytes: 7)
private let list = AttachmentRef(name: "list.json", kind: .text, bytes: 13)

private func evidence(attachments: [AttachmentRef]? = nil, added: [AddedToAppRecord]? = nil, images: Int = 1,
                      packaged: [String: Data]? = nil) -> AgentE2EAttachmentEvidence {
    AgentE2EAttachmentEvidence(
        attachments: attachments ?? [shot, list],
        addedToApp: added ?? [AddedToAppRecord(attachment: "list.json", asset: "list.json")],
        imageBlocksInFirstRequest: images,
        packagedFiles: packaged ?? ["list.json": listJSON],
        expectedImage: "shot.png", expectedAdded: "list.json", expectedAddedData: listJSON)
}

@Suite struct AgentE2EAttachmentVerdictTests {
    @Test func theExpectedAttachmentRunHasNoReasons() {
        #expect(evidence().reasons.isEmpty)
    }

    @Test func failsWhenTheRequestRecordedTheWrongFiles() {
        #expect(evidence(attachments: [shot]).reasons.contains { $0.contains("attachments") })
    }

    @Test func failsWhenTheImageNeverReachedTheModel() {
        #expect(evidence(images: 0).reasons.contains { $0.contains("image block") })
        #expect(evidence(images: 2).reasons.contains { $0.contains("image block") })
    }

    @Test func failsWhenAddToAppWasNotRecordedOnce() {
        #expect(evidence(added: []).reasons.contains { $0.contains("addedToApp") })
        let twice = AddedToAppRecord(attachment: "list.json", asset: "list.json")
        #expect(evidence(added: [twice, twice]).reasons.contains { $0.contains("addedToApp") })
    }

    @Test func failsWhenTheAddedFileIsMissingOrDiffers() {
        #expect(evidence(packaged: [:]).reasons.contains { $0.contains("list.json") && $0.contains(".app") })
        #expect(evidence(packaged: ["list.json": Data("[]".utf8)]).reasons.contains { $0.contains("list.json") && $0.contains("bytes") })
    }

    @Test func failsWhenTheAttachedImageIsBundled() {
        let leaked = evidence(packaged: ["list.json": listJSON, "shot.png": Data([1])])
        #expect(leaked.reasons.contains { $0.contains("shot.png") && $0.contains("bundled") })
    }

    @Test func verdictFoldsInTheAttachmentReasons() {
        let bad = evidence(images: 0)
        let v = AgentE2EVerdict.evaluate(
            builds: [AgentE2EBuild(succeeded: false, errorCount: 1, firstErrorFile: "ContentView.swift", firstErrorLine: 7, hasGuest: false),
                     AgentE2EBuild(succeeded: true, errorCount: 0, firstErrorFile: nil, firstErrorLine: nil, hasGuest: true)],
            outcome: "succeeded", failedBuilds: 1, launchCount: 1, postRequestLaunches: 0,
            expectedErrorFile: "ContentView.swift", expectedErrorLine: 7, designGuideReads: 1, docsLookups: 1,
            events: ["read design guide overview", "looked up docs documentation/swiftui/list (x)"], attachments: bad)
        #expect(v.reasons.contains { $0.contains("image block") })
    }
}
