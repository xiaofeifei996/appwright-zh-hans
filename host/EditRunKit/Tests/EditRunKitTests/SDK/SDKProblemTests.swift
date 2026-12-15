import Foundation
import Testing
@testable import EditRunKit

/// What the person sees when getting the SDK fails: plain sentence-case copy and the one action that helps.
@Suite struct SDKProblemTests {
    static let agreement = URL(string: "https://developer.apple.com/account/")!
    static let downloads: [SDKDownloadError] = [.sessionExpired, .agreementRequired(agreement), .offline,
                                                .insufficientStorage(needed: 463_000_000, available: 120_000_000), .checksumMismatch("usr/lib/a.tbd"),
                                                .rangeUnsupported, .server(503), .unexpectedResponse(302), .corruptDownload, .indexUnavailable,
                                                .updateRequired, .writeFailed, .cancelled]
    static let imports: [SDKImportError] = [.notASliceZip, .missingFile("usr/lib/a.tbd"), .checksumMismatch("usr/lib/a.tbd"),
                                            .insufficientStorage(needed: 90_000_000, available: 1_000_000), .unsupportedVersion("28.0"), .indexUnavailable, .writeFailed]
    static var all: [SDKProblem] { downloads.map(SDKProblem.download) + imports.map { SDKProblem.importing($0, version: "27.2") } }

    @Test func eachDownloadErrorOffersTheActionThatHelps() {
        #expect(SDKProblem.download(.sessionExpired).action == .signIn)
        #expect(SDKProblem.download(.agreementRequired(Self.agreement)).action == .openAgreement(Self.agreement))
        for error in [SDKDownloadError.offline, .checksumMismatch("a"), .corruptDownload, .server(503)] {
            #expect(SDKProblem.download(error).action == .retry, "\(error)")
        }
        #expect(SDKProblem.importing(.checksumMismatch("a"), version: "27.2").action == .chooseFile)
        #expect(SDKProblem.download(.cancelled).action == SDKProblem.Action.none)
    }

    @Test func anImportNamesTheVersionItWasCheckedAgainst() {
        let text = SDKProblem.importing(.checksumMismatch("usr/lib/a.tbd"), version: "27.3").message
        #expect(text.contains("iOS 27.3") && text.contains("Xcode 27.3"))
    }

    @Test func anUnsupportedSliceVersionSaysThisAppwrightCantUseThatSDK() {
        let problem = SDKProblem.importing(.unsupportedVersion("28.0"), version: "27.2")
        #expect(problem.message == "This version of Appwright can't use the iOS 28.0 SDK.")
        #expect(problem.action == .chooseFile)
    }

    @Test func storageShowsNeededAndFree() {
        let text = SDKProblem.download(.insufficientStorage(needed: 463_000_000, available: 120_000_000)).message
        #expect(text.contains("463 MB") && text.contains("120 MB"))
    }

    @Test func noJargonReachesThePerson() {
        let jargon = ["pbzx", "chunk", "index", "cpio", "xip", "http", "range", "cookie", "sha", "checksum", "staging",
                      "journal", "slice", "nil", "error:"]
        for problem in Self.all {
            let text = (problem.title + " " + problem.message).lowercased()
            for word in jargon { #expect(!text.contains(word), "\(word) in \(problem)") }
        }
    }

    @Test func titlesAreSentenceCase() {
        let properNouns: Set<String> = ["Apple", "Apple's", "Mac", "Xcode", "iOS", "SDK", "ID", "Appwright"]
        for problem in Self.all {
            let words = problem.title.split(separator: " ").map(String.init)
            #expect(words.first?.first?.isUppercase == true, "\(problem.title)")
            for word in words.dropFirst() where !properNouns.contains(word) {
                #expect(word.first?.isLowercase == true || word.first?.isNumber == true, "\(problem.title)")
            }
            #expect(!problem.title.hasSuffix("."))
            #expect(problem.message.hasSuffix("."), "\(problem.message)")
        }
    }
}
