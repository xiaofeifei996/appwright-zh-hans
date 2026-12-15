import Testing
import Foundation
@testable import EditRunKit

/// Requests carry the API key in a header, so nothing may persist them: URLSession's shared cache writes
/// request and response (headers included) to `Library/Caches/<bundle>/Cache.db`.
@Suite struct URLSessionTransportTests {
    @Test func configurationKeepsRequestsOffDisk() {
        let config = URLSessionTransport.makeConfiguration()
        #expect(config.urlCache == nil)
        #expect(config.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
        #expect(config.httpCookieStorage == nil)
        #expect(config.urlCredentialStorage == nil)
    }

    /// Waiting for connectivity would hang an offline request for the 7-day resource timeout with no URLError, so the
    /// retry budget and the network pause (which count on the error) would never run.
    @Test func anOfflineRequestFailsWithAnErrorInsteadOfWaiting() {
        #expect(!URLSessionTransport.makeConfiguration().waitsForConnectivity)
    }

    @Test func defaultSessionIsPrivateAndUncached() {
        let session = URLSessionTransport().session
        #expect(session !== URLSession.shared)
        #expect(session.configuration.urlCache == nil)
        #expect(session.configuration.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
    }
}
