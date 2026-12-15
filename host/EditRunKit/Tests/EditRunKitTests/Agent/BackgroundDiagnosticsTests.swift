import Foundation
import Testing
@testable import EditRunKit

@Suite struct BackgroundDiagnosticsTests {
    @Test func theIdentifierPrefixIsAChildOfTheRuntimeBundleID() {
        #expect(BackgroundIdentifiers.prefix(bundleID: "studio.blackpaw.appwright.52M9C6892K")
                == "studio.blackpaw.appwright.52M9C6892K.agent.")
    }

    @Test(arguments: [nil, "", "  "] as [String?])
    func aMissingBundleIDFallsBackToTheStockPrefix(bundleID: String?) {
        #expect(BackgroundIdentifiers.prefix(bundleID: bundleID) == BackgroundIdentifiers.fallbackPrefix)
    }

    @Test func aRefusalLineCarriesTheErrorTheIdentifierTheBundleIDAndTheAppState() {
        let error = NSError(domain: "BGTaskSchedulerErrorDomain", code: 3, userInfo: [NSLocalizedDescriptionKey: "not permitted"])
        let line = BackgroundDiagnostics.refusalLine(error: error, identifier: "a.b.agent.x.1", bundleID: "a.b", isForeground: true)

        #expect(line.hasPrefix(AgentBackgroundCoordinator.backgroundUnavailableNote))
        #expect(line.contains("BGTaskSchedulerErrorDomain 3: not permitted"))
        #expect(line.contains("id=a.b.agent.x.1") && line.contains("bundle=a.b") && line.contains("state=foreground"))
    }

    @Test func aDescribedErrorKeepsItsOwnDescriptionAndANilBundleIDIsSaid() {
        struct Refusal: Error, CustomStringConvertible { let description = "submit: boom" }
        let line = BackgroundDiagnostics.refusalLine(error: Refusal(), identifier: "i", bundleID: nil, isForeground: false)

        #expect(line.contains("submit: boom") && line.contains("bundle=nil") && line.contains("state=background"))
    }
}
