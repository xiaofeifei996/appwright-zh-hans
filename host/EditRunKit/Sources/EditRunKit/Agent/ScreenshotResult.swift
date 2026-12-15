import Foundation

/// What the host read back from a run's capture folder and processed.
public struct CapturedShot: Equatable, Sendable {
    /// The run's folder name, `app-run-<n>`.
    public var run: String
    /// Path of the stored `shot.jpg` relative to the runs root.
    public var file: String
    public var bytes: Int
    public var width: Int
    public var height: Int
    /// The frame came back one colour: no image is sent.
    public var blank: Bool
    /// The guest's `tree.txt`, unparsed; nil when the guest wrote none.
    public var tree: String?
    /// P-11: which moment of a run with steps the picture shows (`step 3`, `after the steps`); nil for the
    /// launch-time screenshot.
    public var label: String?
    public init(run: String, file: String, bytes: Int, width: Int, height: Int, blank: Bool, tree: String?,
                label: String? = nil) {
        self.run = run; self.file = file; self.bytes = bytes; self.width = width; self.height = height
        self.blank = blank; self.tree = tree; self.label = label
    }
}

/// How a screenshot request changes a `run` result: the text the model reads, and the reference that adds the image.
public enum ScreenshotResult {
    /// Images one request may send; a further one is left out and the result says so.
    public static let defaultLimit = 12
    /// Images one `run` call may send (P-11): the final screen and up to two earlier shots.
    public static let perCallLimit = 3
    public static let missing = "No screenshot: the app exited before the capture time."
    public static let blank = "Screenshot came back blank."
    public static func limitReached(_ limit: Int) -> String { "No screenshot: the limit of \(limit) per request is reached." }

    public struct Output: Equatable, Sendable {
        public let text: String
        /// Set only when an image goes to the model.
        public let ref: ScreenshotRef?
        /// Set whenever a frame came back (an image or a blank one), for the run record.
        public let record: ScreenshotRecord?
    }

    /// `capture` is nil when the guest wrote no PNG. A reached cap wins over whatever was captured.
    public static func make(base: String, capture: CapturedShot?, capReached: Bool, limit: Int = defaultLimit) -> Output {
        if capReached { return Output(text: base + "\n" + limitReached(limit), ref: nil, record: nil) }
        guard let capture else { return Output(text: base + "\n" + missing, ref: nil, record: nil) }
        let screen = capture.tree.flatMap { ScreenTree.summary($0) }
        let record = ScreenshotRecord(runId: capture.run, bytes: capture.bytes, blank: capture.blank)
        guard !capture.blank else {
            // The tree is factual even when the pixels are not, so keep it; just don't send an image.
            let text = [base, blank, screen.flatMap { $0.hasSuffix(ScreenTree.unavailable) ? nil : $0 }].compactMap { $0 }
            return Output(text: text.joined(separator: "\n"), ref: nil, record: record)
        }
        let ref = ScreenshotRef(run: capture.run, file: capture.file, bytes: capture.bytes, width: capture.width,
                                height: capture.height, screen: screen)
        return Output(text: base, ref: ref, record: record)
    }

    /// What a run with steps (P-11) sends: `captures` in order (the launch screenshot, the `shot` steps, then the screen
    /// after the steps). The last capture always goes when it has an image; earlier ones fill the rest of `perCall` in
    /// order, within what is left of the request's `limit` after `used`. Labelled pictures get no `Screen (…)` block:
    /// their element lists are already in the step lines. `expected` says a picture was asked for, so none is news.
    public static func make(base: String, captures: [CapturedShot], expected: Bool, used: Int, limit: Int = defaultLimit,
                            perCall: Int = perCallLimit) -> MultiOutput {
        var lines = [base]
        if captures.isEmpty && expected { lines.append(missing) }
        let blanks = captures.filter(\.blank)
        if !blanks.isEmpty { lines.append("Screenshot came back blank: \(names(blanks)).") }
        let images = captures.indices.filter { !captures[$0].blank }
        let allowed = min(perCall, max(0, limit - used))
        var chosen: [Int] = []
        if allowed > 0, let last = images.last {
            chosen = (Array(images.dropLast().prefix(allowed - 1)) + [last])
        }
        let left = images.filter { !chosen.contains($0) }.map { captures[$0] }
        if !chosen.isEmpty { lines.append("Images: \(names(chosen.map { captures[$0] })).") }
        if !left.isEmpty {
            let reason = used + chosen.count >= limit ? "the limit of \(limit) per request is reached" : "at most \(perCall) per run"
            lines.append("Images omitted (\(reason)): \(names(left)).")
        }
        let refs = chosen.map { index -> ScreenshotRef in
            let capture = captures[index]
            let screen = capture.label == nil ? capture.tree.flatMap { ScreenTree.summary($0) } : nil
            return ScreenshotRef(run: capture.run, file: capture.file, bytes: capture.bytes, width: capture.width,
                                 height: capture.height, screen: screen)
        }
        let records = captures.map { ScreenshotRecord(runId: $0.run, bytes: $0.bytes, blank: $0.blank) }
        return MultiOutput(text: lines.joined(separator: "\n"), refs: refs, records: records)
    }

    public struct MultiOutput: Equatable, Sendable {
        public let text: String
        /// The images that go to the model, in order.
        public let refs: [ScreenshotRef]
        /// Every frame that came back (an image or a blank one), for the run record.
        public let records: [ScreenshotRecord]
    }

    private static func names(_ captures: [CapturedShot]) -> String {
        captures.map { $0.label ?? "the screenshot" }.joined(separator: ", ")
    }
}
