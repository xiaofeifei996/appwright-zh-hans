import Foundation
import Testing
@testable import EditRunKit

@Suite struct EnvironmentAppleSessionTests {
    private func session(_ value: String?, variable: String = "APPLE_DOWNLOAD_COOKIE") -> EnvironmentAppleSession {
        let env = value.map { [variable: $0] } ?? [:]
        return EnvironmentAppleSession(variable: variable, environment: { env })
    }

    @Test func picksTheDownloadAuthCookieOutOfAHeaderValue() async throws {
        let cookie = try await session("myacinfo=abc; DSESSIONID=def; ADCDownloadAuth=ghi").downloadCookie()
        #expect(cookie.headerValue == "ADCDownloadAuth=ghi")
    }

    @Test func readsTheNamedVariable() async throws {
        let cookie = try await session("ADCDownloadAuth=xyz", variable: "MY_COOKIE").downloadCookie()
        #expect(cookie.headerValue == "ADCDownloadAuth=xyz")
    }

    @Test(arguments: [nil, "", "   ", "myacinfo=abc; DSESSIONID=def", "ADCDownloadAuth=", "ADCDownloadAuth=a b", "garbage"] as [String?])
    func aMissingOrUnusableCookieIsTheSignInError(value: String?) async {
        await #expect(throws: SDKDownloadError.sessionExpired) { try await session(value).downloadCookie() }
    }

    @Test func aValueThatCouldInjectAHeaderIsRejected() async {
        await #expect(throws: SDKDownloadError.sessionExpired) {
            try await session("ADCDownloadAuth=abc\r\nX-Evil: 1").downloadCookie()
        }
    }

    @Test func theCookieNeverShowsInADescription() async throws {
        let cookie = try await session("ADCDownloadAuth=SECRETVALUE").downloadCookie()
        #expect(!String(describing: cookie).contains("SECRETVALUE"))
    }
}
