import Testing
@testable import EditRunKit

@Suite struct NameDraftTests {
    @Test func blankDraftsCannotBeSubmitted() {
        #expect(!NameDraft.isSubmittable(""))
        #expect(!NameDraft.isSubmittable("   \n\t"))
    }

    @Test func draftsWithVisibleTextCanBeSubmitted() {
        #expect(NameDraft.isSubmittable("Counter"))
        #expect(NameDraft.isSubmittable("  Tip Calc  "))
    }
}
