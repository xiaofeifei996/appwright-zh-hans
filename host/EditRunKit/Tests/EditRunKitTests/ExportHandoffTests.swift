import Testing
import Foundation
@testable import EditRunKit

@Suite struct ExportHandoffTests {
    @Test func startsWithoutAMessage() {
        #expect(ExportHandoff().message == nil)
    }

    @Test func anOpenMenuThatCannotPresentExplainsAndPointsToFiles() {
        var handoff = ExportHandoff()
        handoff.openMenuPresented(false)
        #expect(handoff.message == "No app can open this file. Use Save to Files instead.")
    }

    @Test func aPresentedMenuClearsAnEarlierMessage() {
        var handoff = ExportHandoff()
        handoff.openMenuPresented(false)
        handoff.openMenuPresented(true)
        #expect(handoff.message == nil)
    }

    @Test func aSavedFileShowsTheOpenWithHint() {
        var handoff = ExportHandoff()
        handoff.saveFinished(saved: true)
        #expect(handoff.message == "Open it in Files, then Share → SideStore or AltStore, or long-press → Open with SideStore or AltStore.")
    }

    @Test func theOpenWithHintNamesTheStoreThatInstalledUs() {
        var handoff = ExportHandoff(store: .altStore)
        handoff.saveFinished(saved: true)
        #expect(handoff.message?.contains("Share → AltStore") == true)
    }

    @Test func aCancelledSaveShowsNothing() {
        var handoff = ExportHandoff()
        handoff.openMenuPresented(false)
        handoff.saveFinished(saved: false)
        #expect(handoff.message == nil)
    }
}
