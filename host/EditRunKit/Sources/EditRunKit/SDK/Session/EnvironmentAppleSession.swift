import Foundation

/// A session for command-line runs: the download cookie comes from an environment variable that holds a
/// `Cookie` header value (`scripts/sdk-index/with-apple-cookie` sets `APPLE_DOWNLOAD_COOKIE`). Only the
/// `ADCDownloadAuth` pair is used, the one cookie the app sends. A missing, empty or unusable value is the
/// same `sessionExpired` the app maps to "sign in".
public struct EnvironmentAppleSession: AppleSessionProvider {
    static let cookieName = "ADCDownloadAuth"

    private let variable: String
    private let environment: @Sendable () -> [String: String]

    public init(variable: String, environment: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment }) {
        self.variable = variable
        self.environment = environment
    }

    public func downloadCookie() async throws -> AppleDownloadCookie {
        guard let header = environment()[variable], let cookie = Self.downloadAuth(in: header) else {
            throw SDKDownloadError.sessionExpired
        }
        return cookie
    }

    private static func downloadAuth(in header: String) -> AppleDownloadCookie? {
        for pair in header.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == cookieName else { continue }
            return AppleDownloadCookie(name: cookieName, value: parts[1].trimmingCharacters(in: .whitespaces))
        }
        return nil
    }
}
