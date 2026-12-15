import Foundation

/// The attachment tools: the user's files are references the agent can look at and copy into the app.
extension ProjectToolExecutor {
    func attachmentListing() -> String {
        let list = attachments.list()
        guard !list.isEmpty else { return "Attachments: (none)" }
        return "Attachments:\n" + list.map { "- \($0.name) — \(AssetSize.label($0.bytes)), \($0.kind.rawValue)" }.joined(separator: "\n")
    }

    private func missingAttachment(_ name: String) -> ToolOutcome {
        ToolOutcome(text: "No attachment named \(name). Use list_files to see the attachments.", isError: true)
    }

    func viewAttachment(_ name: String) throws -> ToolOutcome {
        let store = attachments
        guard let ref = store.find(name) else { return missingAttachment(name) }
        switch ref.kind {
        case .image:
            return ToolOutcome(text: "\(ref.name) (image, \(AssetSize.label(ref.bytes)), shown as JPEG)", isError: false, attachment: ref)
        case .text:
            let data = try store.read(name: ref.name, limit: AttachmentLimits.viewTextBytes)
            guard let text = TextSlice.text(from: data, totalBytes: ref.bytes, limit: AttachmentLimits.viewTextBytes) else {
                return ToolOutcome(text: "\(ref.name) isn't valid UTF-8 text.", isError: true)
            }
            return ToolOutcome(text: text, isError: false)
        case .audio, .video, .font, .pdf, .model:
            return ToolOutcome(text: "\(ref.name) is a \(ref.kind.rawValue) file (\(AssetSize.label(ref.bytes))); view_attachment only shows images and text. "
                + "Use add_to_app to put it in the app.", isError: true)
        }
    }

    func addToApp(attachment name: String, as rename: String?) throws -> ToolOutcome {
        let source = attachments
        guard let ref = source.find(name), let sourceURL = source.url(for: ref.name) else { return missingAttachment(name) }
        let store = assets
        let existing = store.list()
        let validated: AssetName.Validated
        switch try validatedAssetPath(rename ?? ref.name, existing: existing) {
        case .failure(let error): return ToolOutcome(text: error.message, isError: true)
        case .success(let ok): validated = ok
        }
        guard validated.kind == ref.kind else {
            return ToolOutcome(text: "\(ref.name) is \(ref.kind.rawValue) data, so its copy needs a \(ref.kind.rawValue) extension; \"\(validated.name)\" is \(validated.kind.rawValue).",
                               isError: true)
        }
        guard ref.bytes <= AssetLimits.downloadBytes else {
            return ToolOutcome(text: "\(ref.name) is \(AssetSize.label(ref.bytes)); assets accept up to \(AssetSize.label(AssetLimits.downloadBytes)) per file.", isError: true)
        }
        let replaced = existing.first { $0.name == validated.name }?.bytes ?? 0
        guard store.totalBytes() - replaced + ref.bytes <= AssetLimits.projectBytes else {
            return ToolOutcome(text: AssetDownloadError.projectFull.message, isError: true)
        }
        let temp = try store.makeTempFile()
        do {
            try FileManager.default.removeItem(at: temp)
            try FileManager.default.copyItem(at: sourceURL, to: temp)
            try store.commit(temp: temp, as: validated.name)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
        let verb = validated.isOverwrite ? "Added \(ref.name) to the app as \(validated.name), which replaced the existing asset" : "Added \(ref.name) to the app as \(validated.name)"
        let loader = validated.name.contains("/")
            ? "Bundle.main.url(forResource:withExtension:subdirectory:) with the folder as subdirectory"
            : "Bundle.main.url(forResource:withExtension:)"
        return ToolOutcome(text: "\(verb) (\(AssetSize.label(ref.bytes))). Load it with \(loader).",
                           isError: false, effect: .addedToApp(attachment: ref.name, asset: validated.name, bytes: ref.bytes))
    }
}
