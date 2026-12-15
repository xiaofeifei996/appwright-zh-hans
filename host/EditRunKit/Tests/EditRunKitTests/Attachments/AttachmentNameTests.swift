import Testing
import Foundation
@testable import EditRunKit

@Suite struct AttachmentNameTests {
    private func name(_ original: String, taken: Set<String> = []) throws -> String {
        try AttachmentName.sanitize(original, taken: taken).get()
    }

    @Test func spacesBecomeUnderscoresAndTheExtensionIsLowercased() throws {
        #expect(try name("IMG 0001.HEIC") == "IMG_0001.heic")
    }

    @Test func runsOfUnsafeCharactersCollapseToOneUnderscore() throws {
        #expect(try name("a  &&  b.json") == "a_b.json")
    }

    @Test func aLeadingDotOrHyphenBecomesAnUnderscore() throws {
        #expect(try name(".hidden.png") == "_hidden.png")
        #expect(try name("-x.png") == "_x.png")
    }

    @Test func nonAsciiCharactersAreReplaced() throws {
        #expect(try name("ü✓.json") == "_.json")
    }

    @Test func anEmptyStemBecomesFile() throws {
        #expect(try name(".png") == "file.png")
    }

    @Test func aLongNameIsTruncatedToFitKeepingTheExtension() throws {
        let result = try name(String(repeating: "a", count: 200) + ".json")
        #expect(result.count == AssetName.maxLength)
        #expect(result.hasSuffix(".json"))
        #expect(AssetName.isPlainName(result))
    }

    @Test func pathComponentsAreDropped() throws {
        #expect(try name("../../etc/x.png") == "x.png")
        #expect(try name("a/b.png") == "b.png")
    }

    @Test func aCaseDifferentCollisionGetsASuffix() throws {
        #expect(try name("a.PNG", taken: ["a.png"]) == "a-2.png")
    }

    @Test func suffixesCountUpPastExistingSuffixes() throws {
        #expect(try name("a.png", taken: ["a.png", "a-2.png"]) == "a-3.png")
    }

    @Test func aCollisionOnALongNameStillFitsTheLimit() throws {
        let long = String(repeating: "a", count: 200) + ".json"
        let first = try name(long)
        let second = try name(long, taken: [first])
        #expect(second != first)
        #expect(second.count <= AssetName.maxLength)
        #expect(AssetName.isPlainName(second))
    }

    @Test(arguments: ["x.exe", "x", "x.swift", "noext."])
    func unsupportedTypesAreRejected(original: String) {
        guard case .failure(.unsupportedType) = AttachmentName.sanitize(original, taken: []) else {
            Issue.record("\(original) should be rejected"); return
        }
    }

    @Test func everyRejectionHasAOneLineReason() {
        let rejects: [AttachmentReject] = [.unsupportedType("exe"), .tooLarge(11 << 20), .contentMismatch("a PNG"),
                                           .unreadable, .tooMany(4), .projectFull]
        for reject in rejects {
            #expect(!reject.reason.isEmpty)
            #expect(!reject.reason.contains("\n"))
        }
    }

    @Test func limitsMatchTheSpec() {
        #expect(AttachmentLimits.maxPerMessage == 4)
        #expect(AttachmentLimits.fileBytes == 10 << 20)
        #expect(AttachmentLimits.projectBytes == 50 << 20)
        #expect(AttachmentLimits.textBlockBytes == 16 << 10)
    }
}
