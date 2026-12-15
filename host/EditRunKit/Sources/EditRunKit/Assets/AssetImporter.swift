import Foundation

public enum AssetImportError: Error, Equatable, Sendable {
    case rejected(AttachmentReject)
    /// Adding the file would take the project's assets past their quota.
    case assetsFull
    case failed(String)

    /// One line for the sheet.
    public var reason: String {
        switch self {
        case .rejected(let reject): reject.reason
        case .assetsFull: "The project's assets are full (\(AssetSize.label(AssetLimits.projectBytes)))."
        case .failed(let message): "Couldn't add the file: \(message)"
        }
    }
}

/// Puts a file the user picked straight into a project's `Assets/`, as the Assets sheet's Add button does. The name is
/// sanitized and made unique, so an import never replaces an existing asset; the same size, content and quota
/// rules as every other way of getting a file into the assets apply.
public enum AssetImporter {
    /// Returns the asset's name. On failure the staged file is left where it was, for the caller to clean up.
    public static func importAsset(staged: StagedAttachment, into assets: ProjectAssetStore,
                                   swiftFiles: [String]) -> Result<String, AssetImportError> {
        let existing = assets.list()
        let taken = Set(existing.map(\.name) + swiftFiles)
        let name: String
        switch AttachmentName.sanitize(staged.originalName, taken: taken) {
        case .failure(let reject): return .failure(.rejected(reject))
        case .success(let ok): name = ok
        }
        // The staged file as it is now: never the recorded size, and never a link.
        let size: Int
        switch ProjectAttachmentStore.verifiedSize(of: staged) {
        case .failure(let reject): return .failure(.rejected(reject))
        case .success(let real): size = real
        }
        guard size <= AssetLimits.downloadBytes else { return .failure(.rejected(.tooLarge(size))) }
        let ext = AssetName.fileExtension(of: name)
        guard let handle = try? FileHandle(forReadingFrom: staged.url) else { return .failure(.rejected(.unreadable)) }
        let prefix = (try? handle.read(upToCount: MagicBytes.prefixLength)) ?? Data()
        try? handle.close()
        guard MagicBytes.matches(extension: ext, prefix: prefix) else {
            return .failure(.rejected(.contentMismatch(MagicBytes.expectation(extension: ext))))
        }
        guard assets.totalBytes() + size <= AssetLimits.projectBytes else { return .failure(.assetsFull) }
        do { try assets.commit(temp: staged.url, as: name) } catch { return .failure(.failed(error.localizedDescription)) }
        return .success(name)
    }
}
