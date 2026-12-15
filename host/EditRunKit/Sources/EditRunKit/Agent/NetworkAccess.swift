import Foundation

/// A validated `request_network_access` call.
public struct NetworkAccessRequest: Equatable, Sendable {
    public let domain: NetworkDomain
    public let reason: String
    public init(domain: NetworkDomain, reason: String) { self.domain = domain; self.reason = reason }
}

/// What an approval card shows: the domain (canonical `host[:port]`), the agent's reason and whether it is local.
public struct NetworkApproval: Codable, Equatable, Sendable {
    public let domain: String
    public let reason: String
    public let isLocal: Bool
    public init(domain: String, reason: String, isLocal: Bool) {
        self.domain = domain; self.reason = reason; self.isLocal = isLocal
    }
}

/// The `request_network_access` tool: its schema, input validation and results. It rides the `ask_user` machinery:
/// the request becomes a one-question batch (`batch(toolUseID:request:)`) whose answer is Allow or Don't Allow.
public enum RequestNetworkAccess {
    public static let name = "request_network_access"
    public static let allow = "Allow"
    public static let deny = "Don't Allow"
    public static let questionID = "network_access"
    public static let maxReasonLength = 200
    static let alone = "request_network_access must be the only tool call in its turn; the other calls ran. Ask again on its own."
    static let unavailable = "The user isn't available to approve network access; build without the network and say so in the summary."

    public static let spec = ToolSpec(
        name: name,
        description: "Ask the user to approve one network domain for this app and wait for the answer. Call it before "
            + "writing code that connects to the domain, on its own, never together with other tools. Domains the user "
            + "already approved for this project are approved at once.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "domain": .object([
                    "type": .string("string"),
                    "description": .string("A host with an optional port, such as api.open-meteo.com, komga.local:25600 "
                        + "or 192.168.1.20. No scheme, path or wildcard."),
                ]),
                "reason": .object([
                    "type": .string("string"),
                    "description": .string("One short sentence the user sees: what the app uses the domain for."),
                ]),
            ]),
            "required": .array([.string("domain"), .string("reason")]),
            "additionalProperties": .bool(false),
        ]))

    // MARK: Validation

    public static func validate(_ input: JSONValue?) -> Result<NetworkAccessRequest, ToolInputError> {
        guard let input else {
            return .failure(ToolInputError("The input for \(name) was truncated or was not valid JSON."))
        }
        guard case .object(let members) = input else {
            return .failure(ToolInputError("The input for \(name) must be a JSON object."))
        }
        if let extra = members.first(where: { $0.key != "domain" && $0.key != "reason" }) {
            return .failure(ToolInputError("Unexpected key \"\(extra.key)\" for \(name). Allowed keys: domain, reason."))
        }
        guard let rawDomain = input["domain"]?.stringValue else {
            return .failure(ToolInputError("Missing required key \"domain\" for \(name), which must be a string."))
        }
        guard let rawReason = input["reason"]?.stringValue,
              case let reason = rawReason.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else {
            return .failure(ToolInputError("Missing required key \"reason\" for \(name): one short sentence for the user."))
        }
        guard reason.count <= maxReasonLength else {
            return .failure(ToolInputError("\"reason\" for \(name) is too long; use one short sentence (under \(maxReasonLength) characters)."))
        }
        return NetworkDomain.parse(rawDomain).map { NetworkAccessRequest(domain: $0, reason: reason) }
    }

    // MARK: Batch and results

    public static func batch(toolUseID: String, request: NetworkAccessRequest) -> AgentQuestionBatch {
        AgentQuestionBatch(
            toolUseID: toolUseID,
            questions: [AgentQuestion(id: questionID, question: request.reason, options: [allow, deny], allowText: false)],
            approval: NetworkApproval(domain: request.domain.value, reason: request.reason, isLocal: request.domain.isLocal))
    }

    public static func result(approved: Bool, domain: String) -> String {
        approved
            ? "approved: the user allowed \(domain) for this project. Your app may call it."
            : "denied: the user didn't allow \(domain). Build without it, or ask the user what they want instead."
    }

    public static func alreadyApproved(domain: String) -> String {
        "approved: \(domain) was already approved for this project. Your app may call it."
    }
}

extension AgentQuestionBatch {
    /// Whether `answers` allow the batch's domain. Only an explicit Allow does; "you decide" or no answer denies.
    public func isApproved(by answers: [AgentAnswer]) -> Bool {
        answers.contains { $0.questionID == RequestNetworkAccess.questionID && $0.choice == RequestNetworkAccess.allow && !$0.youDecide }
    }

    /// The tool result for `answers`: `approved` / `denied` for an approval, the answers' JSON for questions.
    public func resultText(for answers: [AgentAnswer]) -> String {
        guard let approval else { return AskUser.result(for: questions, answers: answers) }
        return RequestNetworkAccess.result(approved: isApproved(by: answers), domain: approval.domain)
    }
}
