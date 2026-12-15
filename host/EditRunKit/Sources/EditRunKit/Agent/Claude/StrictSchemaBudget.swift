import Foundation

/// What a set of strict tool schemas costs against the API's per-request limits: at most 24 optional parameters
/// (properties not in `required`) and 16 union-typed ones (`anyOf` or a type array), summed over every strict tool and
/// counted through nested objects and array items. Like the 20-strict-tool cap, a request over either limit is
/// rejected outright, so `ClaudeRequest` checks both before it marks tools strict.
struct StrictSchemaBudget: Equatable {
    static let maxOptional = 24
    static let maxUnion = 16

    var optional = 0
    var union = 0

    init(optional: Int = 0, union: Int = 0) { self.optional = optional; self.union = union }

    /// The cost of one tool's input schema, as encoded.
    init(schema: JSONValue) {
        self = Self.count(schema)
    }

    var fits: Bool { optional <= Self.maxOptional && union <= Self.maxUnion }

    static func + (lhs: Self, rhs: Self) -> Self { Self(optional: lhs.optional + rhs.optional, union: lhs.union + rhs.union) }

    private static func count(_ schema: JSONValue) -> Self {
        var total = Self()
        if case .object(let properties)? = schema["properties"] {
            let required = Set(schema["required"].flatMap(strings) ?? [])
            for property in properties {
                if !required.contains(property.key) { total.optional += 1 }
                if isUnion(property.value) { total.union += 1 }
                total = total + count(property.value)
            }
        }
        if let items = schema["items"] { total = total + count(items) }
        if case .array(let branches)? = schema["anyOf"] { total = branches.reduce(total) { $0 + count($1) } }
        return total
    }

    private static func isUnion(_ schema: JSONValue) -> Bool {
        if schema["anyOf"] != nil { return true }
        if case .array? = schema["type"] { return true }
        return false
    }

    private static func strings(_ value: JSONValue) -> [String]? {
        guard case .array(let items) = value else { return nil }
        return items.compactMap(\.stringValue)
    }
}
