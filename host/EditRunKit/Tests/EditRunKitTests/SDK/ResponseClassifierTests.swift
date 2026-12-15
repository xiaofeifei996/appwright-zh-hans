import Foundation
import Testing
@testable import EditRunKit

@Suite struct ResponseClassifierTests {
    private let range = 100..<200

    private func info(_ status: Int, contentRange: String? = nil, location: String? = nil, type: String? = nil) -> ResponseInfo {
        ResponseInfo(status: status, contentRange: contentRange, location: location.flatMap(URL.init(string:)), contentType: type)
    }

    @Test func partialContentWithTheRequestedRangeIsOK() {
        #expect(ResponseClassifier.classify(info(206, contentRange: "bytes 100-199/5000"), requested: range) == nil)
    }

    @Test func partialContentForADifferentRangeIsRejected() {
        #expect(ResponseClassifier.classify(info(206, contentRange: "bytes 0-99/5000"), requested: range) == .unexpectedResponse(206))
        #expect(ResponseClassifier.classify(info(206), requested: range) == .unexpectedResponse(206))
    }

    @Test func fullContentMeansRangeUnsupported() {
        #expect(ResponseClassifier.classify(info(200), requested: range) == .rangeUnsupported)
    }

    @Test(arguments: [401, 403])
    func unauthorizedMeansSessionExpired(status: Int) {
        #expect(ResponseClassifier.classify(info(status), requested: range) == .sessionExpired)
    }

    @Test(arguments: ["https://idmsa.apple.com/IDMSWebAuth/signin?appIdKey=x", "https://developer.apple.com/account/", "/account/login"])
    func redirectToSignInMeansSessionExpired(location: String) {
        #expect(ResponseClassifier.classify(info(302, location: location), requested: range) == .sessionExpired)
    }

    @Test func redirectToTermsMeansAgreementRequired() {
        let result = ResponseClassifier.classify(info(302, location: "https://developer.apple.com/terms/agree?token=SECRET"), requested: range)
        #expect(result == .agreementRequired(URL(string: "https://developer.apple.com/terms/agree")!))
    }

    @Test func anHTMLBodyMeansAgreementRequired() {
        #expect(ResponseClassifier.classify(info(200, type: "text/html; charset=utf-8"), requested: range)
                == .agreementRequired(ResponseClassifier.agreementPage))
    }

    @Test(arguments: [500, 503, 429])
    func serverTroubleIsReported(status: Int) {
        #expect(ResponseClassifier.classify(info(status), requested: range) == .server(status))
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dataNotAllowed])
    func offlineCodesMeanOffline(code: URLError.Code) {
        #expect(ResponseClassifier.classify(URLError(code)) == .offline)
    }
}
