import Testing
@testable import EditRunKit

@Suite struct AgentBackgroundNoteTests {
    @Test func theNoteShowsExactlyWhenRegistrationWasRefused() {
        #expect(AgentBackgroundNote.text(for: .registrationRefused)
                == "Background runs aren't available with this install. Keep Appwright open while the agent works.")
        #expect(AgentBackgroundNote.text(for: .available) == nil)
        #expect(AgentBackgroundNote.text(for: .unknown) == nil)
    }
}
