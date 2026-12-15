import Foundation

/// One thing the agent asks the running app to do during a `run` (P-11). The guest performs it in-process with
/// accessibility activation and UIControl actions; there is no touch synthesis.
///
/// `id` is the `[n]` of an element in the latest element list and `label` the text the agent expects there. The guest
/// re-walks the tree before each step, so the pair resolves as: the label at `id` matches, else the one element with
/// that label, else `stale` (or `notFound` when `id` doesn't exist). A nil `label` (scroll, type) acts on `id` alone.
public enum AgentRunStep: Equatable, Sendable {
    public enum ScrollDirection: String, Codable, Equatable, Sendable, CaseIterable { case up, down }

    case tap(id: Int, label: String)
    case scroll(id: Int?, label: String?, direction: ScrollDirection)
    case type(id: Int, label: String?, text: String, clear: Bool)
    case back
    case wait(ms: Int)
    case shot

    public var op: String {
        switch self {
        case .tap: "tap"
        case .scroll: "scroll"
        case .type: "type"
        case .back: "back"
        case .wait: "wait"
        case .shot: "shot"
        }
    }

    public var isShot: Bool { self == .shot }

    /// The step in the guest's `.act` form; also how run records keep it.
    public var json: JSONValue {
        switch self {
        case .tap(let id, let label):
            .object(["op": .string(op), "id": .int(id), "label": .string(label)])
        case .scroll(let id, let label, let direction):
            .object([Self.member("op", .string(op))] + Self.optional("id", id.map(JSONValue.int))
                    + Self.optional("label", label.map(JSONValue.string)) + [Self.member("dir", .string(direction.rawValue))])
        case .type(let id, let label, let text, let clear):
            .object([Self.member("op", .string(op)), Self.member("id", .int(id))]
                    + Self.optional("label", label.map(JSONValue.string))
                    + [Self.member("text", .string(text)), Self.member("clear", .bool(clear))])
        case .back, .shot:
            .object(["op": .string(op)])
        case .wait(let ms):
            .object(["op": .string(op), "ms": .int(ms)])
        }
    }

    private static func member(_ key: String, _ value: JSONValue) -> JSONValue.Member { .init(key: key, value: value) }
    private static func optional(_ key: String, _ value: JSONValue?) -> [JSONValue.Member] {
        value.map { [member(key, $0)] } ?? []
    }
}

extension AgentRunStep: Codable {
    public init(from decoder: Decoder) throws {
        let value = try JSONValue(from: decoder)
        switch AgentRunSteps.step(from: value, at: 0) {
        case .success(let step): self = step
        case .failure(let error):
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: error.message))
        }
    }

    public func encode(to encoder: Encoder) throws { try json.encode(to: encoder) }
}

public struct AgentRunStepError: Error, Equatable, Sendable {
    /// One line, written for the model to act on.
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// Parses and checks `run`'s `steps`. The guest checks the same caps again (`GuestAct.m`), as it trusts no file.
public enum AgentRunSteps {
    public static let maxSteps = 8
    public static let waitRange = 1...2000
    /// The guest numbers at most this many elements (`kMaxNodes` in GuestTree.m).
    public static let idRange = 0...399
    public static let maxLabelChars = 80
    public static let maxTextChars = 500

    /// The steps, or an empty list when `value` is nil (no `steps` key).
    public static func parse(_ value: JSONValue?) -> Result<[AgentRunStep], AgentRunStepError> {
        guard let value else { return .success([]) }
        guard case .array(let items) = value else { return .failure(.init("steps must be an array of step objects.")) }
        guard items.count <= maxSteps else {
            return .failure(.init("run takes at most \(maxSteps) steps per call, but got \(items.count). Split them across runs."))
        }
        var steps: [AgentRunStep] = []
        for (index, item) in items.enumerated() {
            switch step(from: item, at: index) {
            case .success(let step): steps.append(step)
            case .failure(let error): return .failure(error)
            }
        }
        return .success(steps)
    }

    /// The `.act` file the guest reads: a JSON array of step objects.
    public static func actJSON(_ steps: [AgentRunStep]) -> String {
        JSONValue.array(steps.map(\.json)).serialized()
    }

    private static let keys: [String: Set<String>] = [
        "tap": ["op", "id", "label"],
        "scroll": ["op", "id", "label", "dir"],
        "type": ["op", "id", "label", "text", "clear"],
        "back": ["op"],
        "wait": ["op", "ms"],
        "shot": ["op"],
    ]

    static func step(from item: JSONValue, at index: Int) -> Result<AgentRunStep, AgentRunStepError> {
        let place = "step \(index + 1)"
        guard case .object(let members) = item else { return .failure(.init("\(place) must be an object with an op.")) }
        guard let op = item["op"]?.stringValue, let allowed = keys[op] else {
            return .failure(.init("\(place) needs an op: one of \(keys.keys.sorted().joined(separator: ", "))."))
        }
        if let extra = members.first(where: { !allowed.contains($0.key) }) {
            return .failure(.init("Unexpected key \"\(extra.key)\" in \(place) (\(op)). Allowed keys: \(allowed.sorted().joined(separator: ", "))."))
        }
        let fields = Fields(item: item, place: "\(place) (\(op))")
        switch op {
        case "tap":
            return fields.id(required: true).flatMap { id in
                fields.label(required: true).map { .tap(id: id!, label: $0!) }
            }
        case "scroll":
            guard let raw = item["dir"]?.stringValue, let direction = AgentRunStep.ScrollDirection(rawValue: raw) else {
                return .failure(.init("\(place) (scroll) needs dir: up or down."))
            }
            return fields.id(required: false).flatMap { id in
                fields.label(required: false).map { .scroll(id: id, label: $0, direction: direction) }
            }
        case "type":
            guard let text = item["text"]?.stringValue else { return .failure(.init("\(place) (type) needs text, a string.")) }
            guard text.count <= maxTextChars else {
                return .failure(.init("\(place) (type): text is at most \(maxTextChars) characters."))
            }
            var clear = false
            if let raw = item["clear"] {
                guard case .bool(let flag) = raw else { return .failure(.init("\(place) (type): clear must be true or false.")) }
                clear = flag
            }
            return fields.id(required: true).flatMap { id in
                fields.label(required: false).map { .type(id: id!, label: $0, text: text, clear: clear) }
            }
        case "wait":
            guard let ms = item["ms"].flatMap(Self.exactInteger), waitRange.contains(ms) else {
                return .failure(.init("\(place) (wait) needs ms, an integer from \(waitRange.lowerBound) to \(waitRange.upperBound)."))
            }
            return .success(.wait(ms: ms))
        case "back": return .success(.back)
        default: return .success(.shot)
        }
    }

    private struct Fields {
        let item: JSONValue
        let place: String

        func id(required: Bool) -> Result<Int?, AgentRunStepError> {
            guard let raw = item["id"] else {
                return required ? .failure(.init("\(place) needs id, the [n] of an element in the latest list.")) : .success(nil)
            }
            guard let id = AgentRunSteps.exactInteger(raw), AgentRunSteps.idRange.contains(id) else {
                return .failure(.init("\(place): id must be an element number from the latest list (\(AgentRunSteps.idRange.lowerBound)–\(AgentRunSteps.idRange.upperBound))."))
            }
            return .success(id)
        }

        func label(required: Bool) -> Result<String?, AgentRunStepError> {
            guard let raw = item["label"] else {
                return required ? .failure(.init("\(place) needs label, the element's text as the latest list shows it.")) : .success(nil)
            }
            guard let label = raw.stringValue, !label.isEmpty, label.count <= AgentRunSteps.maxLabelChars else {
                return .failure(.init("\(place): label must be the element's text from the list, 1 to \(AgentRunSteps.maxLabelChars) characters."))
            }
            return .success(label)
        }
    }

    private static func exactInteger(_ value: JSONValue) -> Int? {
        guard case .number(let literal) = value, let number = Double(literal), number.isFinite else { return nil }
        return Int(exactly: number)
    }
}
