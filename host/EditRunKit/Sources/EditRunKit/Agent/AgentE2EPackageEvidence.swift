import Foundation

/// What the package script left behind: the packages `agent.json` kept, the `compiledPackage` rows the feed showed, and
/// whether the linked app carries code from the package. The script adds WordKit, which needs TallyKit from 1.0.0 while
/// TallyKit has tags 1.0.0, 1.1.0 and 2.0.0, so the resolver must pin 1.1.0.
public struct AgentE2EPackageEvidence: Codable, Equatable, Sendable {
    public static let root = "https://github.com/appwright-fixtures/wordkit"
    public static let dependency = "https://github.com/appwright-fixtures/tallykit"
    public static let dependencyTag = "1.1.0"
    /// Package names the first build must have compiled, as the feed's rows name them.
    public static let compiledNames = ["TallyKit", "WordKit"]
    /// Builds the whole script runs: the asset script's four, then the first with packages and an app-only rebuild.
    public static let expectedBuilds = 6

    /// `agent.json`'s `packages`; nil when the key is absent.
    public let records: [PackageRecord]?
    /// Every `compiledPackage` row in the request's log, in order.
    public let compiledNames: [String]
    /// The packaged executable holds a string that only the package's code contains. (The simulator's `run` is a stub, so
    /// the marker's output can't be read there; this proves the package was linked in.)
    public let executableHasPackageCode: Bool

    public init(records: [PackageRecord]?, compiledNames: [String], executableHasPackageCode: Bool) {
        self.records = records; self.compiledNames = compiledNames; self.executableHasPackageCode = executableHasPackageCode
    }

    var reasons: [String] {
        var reasons: [String] = []
        if let records, !records.isEmpty {
            if !records.contains(where: { $0.url == Self.root }) { reasons.append("agent.json packages has no \(Self.root)") }
            switch records.first(where: { $0.url == Self.dependency }) {
            case nil: reasons.append("agent.json packages has no \(Self.dependency)")
            case let found? where found.tag != Self.dependencyTag:
                reasons.append("\(Self.dependency) was pinned at \(found.tag), expected \(Self.dependencyTag) (newest below the next major)")
            default: break
            }
        } else {
            reasons.append("agent.json has no packages")
        }
        for name in Self.compiledNames where !compiledNames.contains(name) {
            reasons.append("the log has no compiledPackage row for \(name)")
        }
        if !executableHasPackageCode { reasons.append("the packaged executable holds no code from the package") }
        return reasons
    }
}
