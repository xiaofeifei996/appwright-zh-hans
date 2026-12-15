import Testing
@testable import EditRunKit

@Suite struct StoreCopyTests {
    @Test func storeNameFallsBackToBothStores() {
        #expect(StoreCopy.storeName(nil) == "SideStore or AltStore")
        #expect(StoreCopy.storeName(.altStore) == "AltStore")
        #expect(StoreCopy.storeName(.sideStore) == "SideStore")
    }

    @Test func reinstallHintNamesTheDetectedStoreOrBoth() {
        #expect(StoreCopy.reinstallHint(nil) == "Reinstall Appwright from SideStore or AltStore")
        #expect(StoreCopy.reinstallHint(.sideStore) == "Reinstall Appwright from SideStore")
    }

    @Test func shareHintNamesTheStore() {
        #expect(StoreCopy.shareHint(.altStore).contains("Share → AltStore"))
        #expect(StoreCopy.shareHint(.sideStore).contains("Share → SideStore"))
        #expect(StoreCopy.shareHint(nil).contains("Share → SideStore or AltStore"))
    }

    @Test func openFailedAltStoreSuggestsUpdateOrFile() {
        #expect(StoreCopy.openFailed(.altStore)
            == "Couldn't open AltStore. Update to the latest AltStore Classic, or import a .p12 file instead.")
        #expect(StoreCopy.openFailed(.sideStore).hasPrefix("Couldn't open SideStore."))
    }

    @Test func retryHintNamesTheStoreOrTheFile() {
        #expect(StoreCopy.retryHint(.store(.altStore)) == "Tap Import from AltStore again.")
        #expect(StoreCopy.retryHint(.file) == "Choose the .p12 file again.")
    }

    @Test func importLabels() {
        #expect(StoreCopy.importLabel(.store(.sideStore)) == "Import from SideStore")
        #expect(StoreCopy.importLabel(.file) == "Import .p12 File…")
    }

    @Test func exportLabelNamesTheDetectedStoreOrIsNeutral() {
        #expect(StoreCopy.exportLabel(.altStore) == "Export to AltStore…")
        #expect(StoreCopy.exportLabel(nil) == "Export IPA…")
    }

    @Test func missingCertificateCopyIsStoreNeutralUnlessDetected() {
        #expect(StoreCopy.importCertificateHint(nil) == "Import one from SideStore or AltStore in Settings.")
        #expect(StoreCopy.importCertificateHint(.altStore) == "Import one from AltStore in Settings.")
    }

    @Test func noticeButtonImportsFromTheDetectedStoreOrOpensTheChoices() {
        #expect(StoreCopy.noticeImportLabel(.altStore) == "Import from AltStore")
        #expect(StoreCopy.noticeImportLabel(nil) == "Import Certificate…")
    }

    @Test func blockedLaunchCopyNamesTheStore() {
        #expect(StoreCopy.signatureRejectedHint(.altStore) == "The signing certificate was rejected. Import it again from AltStore.")
        #expect(StoreCopy.signatureRejectedHint(nil).contains("SideStore or AltStore"))
        #expect(StoreCopy.runtimeMissingHint(nil) == "The app runtime is missing. Reinstall Appwright from SideStore or AltStore.")
    }

    @Test func exportSheetCopyNamesTheStoreOrStaysNeutral() {
        #expect(StoreCopy.exportTitle(.altStore) == "Export to AltStore")
        #expect(StoreCopy.exportTitle(nil) == "Export IPA")
        #expect(StoreCopy.openInLabel(.sideStore) == "Open in SideStore")
        #expect(StoreCopy.openInLabel(nil) == "Open in…")
        #expect(StoreCopy.exportOpenNote(.altStore).hasPrefix("Open it in AltStore, or save it to Files"))
        #expect(StoreCopy.exportOpenNote(.altStore).contains("AltStore signs and installs it."))
        #expect(StoreCopy.exportOpenNote(nil).contains("SideStore or AltStore signs and installs it."))
        #expect(StoreCopy.limitsNote(.altStore) == "It counts toward your AltStore app limits.")
        #expect(StoreCopy.limitsNote(nil) == "It counts toward your SideStore or AltStore app limits.")
    }
}
