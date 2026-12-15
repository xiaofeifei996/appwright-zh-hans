import Foundation

/// What the attachment script's `-agent-e2e` run left behind: the files `agent.json` says were attached and added,
/// the image blocks the model was sent, and which of the attached files ended up in the packaged guest `.app`.
public struct AgentE2EAttachmentEvidence: Codable, Equatable, Sendable {
    public let attachments: [AttachmentRef]
    public let addedToApp: [AddedToAppRecord]
    /// Image blocks in the first request the backend received (the attached picture, expanded for the API).
    public let imageBlocksInFirstRequest: Int
    public let packagedFiles: [String: Data]
    public let expectedImage: String
    public let expectedAdded: String
    public let expectedAddedData: Data

    public init(attachments: [AttachmentRef], addedToApp: [AddedToAppRecord], imageBlocksInFirstRequest: Int,
                packagedFiles: [String: Data], expectedImage: String, expectedAdded: String, expectedAddedData: Data) {
        self.attachments = attachments; self.addedToApp = addedToApp
        self.imageBlocksInFirstRequest = imageBlocksInFirstRequest; self.packagedFiles = packagedFiles
        self.expectedImage = expectedImage; self.expectedAdded = expectedAdded; self.expectedAddedData = expectedAddedData
    }

    public var reasons: [String] {
        var reasons: [String] = []
        let names = attachments.map(\.name)
        if names != [expectedImage, expectedAdded] {
            reasons.append("agent.json attachments were \(names), expected [\(expectedImage), \(expectedAdded)]")
        }
        if imageBlocksInFirstRequest != 1 {
            reasons.append("the first request carried \(imageBlocksInFirstRequest) image blocks, expected 1")
        }
        if addedToApp != [AddedToAppRecord(attachment: expectedAdded, asset: expectedAdded)] {
            reasons.append("agent.json addedToApp was \(addedToApp.map { "\($0.attachment)→\($0.asset)" }), expected \(expectedAdded) once")
        }
        if let found = packagedFiles[expectedAdded] {
            if found != expectedAddedData {
                reasons.append("\(expectedAdded) in the packaged .app has \(found.count) bytes that differ from the attachment's \(expectedAddedData.count)")
            }
        } else {
            reasons.append("\(expectedAdded) is missing from the packaged .app")
        }
        if packagedFiles[expectedImage] != nil {
            reasons.append("\(expectedImage) was attached but not added, yet it is bundled in the .app")
        }
        return reasons
    }
}
