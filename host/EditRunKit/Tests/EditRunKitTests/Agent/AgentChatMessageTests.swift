import Testing
import Foundation
@testable import EditRunKit

@Suite struct AgentChatMessageTests {
    private let files = ["App.swift", "ContentView.swift", "New.swift"]

    @Test func composeWithoutChangesIsThePromptAndFileList() {
        let text = AgentChatMessage.compose(prompt: "make it bigger", files: files, userChanged: .none)
        #expect(text == """
        make it bigger

        The project currently contains these files:
        - App.swift
        - ContentView.swift
        - New.swift
        """)
    }

    @Test func composePrefixesChangedFilesInProjectOrderWithDeletedLast() {
        let changes = FileHashes.Changes(added: ["New.swift"], modified: ["ContentView.swift"], deleted: ["Old.swift", "Gone.swift"])
        let text = AgentChatMessage.compose(prompt: "go", files: files, userChanged: changes)
        #expect(text.hasPrefix(
            "Files changed by the user since your last turn: ContentView.swift, New.swift, Gone.swift (deleted), Old.swift (deleted)\n\ngo\n\n"))
    }

    @Test func composeListsAttachmentsInOrderAfterThePrompt() {
        let refs = [AttachmentRef(name: "shot.png", kind: .image, bytes: 2_100_000),
                    AttachmentRef(name: "data.json", kind: .text, bytes: 120)]
        let text = AgentChatMessage.compose(prompt: "like this", files: files, userChanged: .none, attachments: refs)
        let lines = text.components(separatedBy: "\n\n")
        #expect(lines[0] == "like this")
        #expect(lines[1] == "Attached (in order): 1. shot.png (image, 2.0 MB), 2. data.json (text, 120 B)")
        #expect(lines[2].hasPrefix("The project currently contains"))
    }

    @Test func composeWithoutAttachmentsHasNoAttachedLine() {
        #expect(!AgentChatMessage.compose(prompt: "x", files: files, userChanged: .none).contains("Attached"))
    }
}

@Suite struct AgentChatMessageNotesTests {
    private let files = ["App.swift"]

    @Test func composeAppendsAProjectNotesSectionAfterTheOtherSections() {
        let text = AgentChatMessage.compose(prompt: "go", files: files, userChanged: .none, approvedDomains: ["a.com"],
                                            notes: "Purpose: tides.")
        #expect(text == """
        go

        The project currently contains these files:
        - App.swift

        Approved domains: a.com

        Project notes:
        Purpose: tides.
        """)
    }

    @Test(arguments: [nil, "", "  \n"] as [String?])
    func noSectionWhenThereAreNoNotes(notes: String?) {
        #expect(AgentChatMessage.compose(prompt: "go", files: files, userChanged: .none, notes: notes)
                == AgentChatMessage.compose(prompt: "go", files: files, userChanged: .none))
    }

    @Test func composeWithoutNotesIsByteIdenticalToBefore() {
        #expect(AgentChatMessage.compose(prompt: "go", files: files, userChanged: .none)
                == "go\n\nThe project currently contains these files:\n- App.swift")
    }
}
