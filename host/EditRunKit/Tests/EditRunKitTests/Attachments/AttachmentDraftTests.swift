import Testing
import Foundation
@testable import EditRunKit

private final class MemoryNotice: AttachmentNoticeStoring, @unchecked Sendable {
    var hasSeenNotice = false
}

@Suite struct AttachmentDraftTests {
    private func staged(_ name: String) -> StagedAttachment {
        StagedAttachment(url: URL(fileURLWithPath: "/tmp/staging/\(name)"), originalName: name,
                         kind: AssetKind(fileName: name) ?? .text, bytes: 10)
    }

    private func ready(_ draft: inout AttachmentDraft, _ names: String...) {
        for name in names { draft.add(name: name, .success(staged(name))) }
    }

    @Test func readyChipsKeepTheOrderTheyWereAddedIn() {
        var draft = AttachmentDraft()
        ready(&draft, "a.png", "b.json")
        #expect(draft.readyFiles.map(\.originalName) == ["a.png", "b.json"])
        #expect(draft.chips.map(\.name) == ["a.png", "b.json"])
    }

    @Test func theFifthReadyFileIsRejectedWithTheLimitReason() {
        var draft = AttachmentDraft()
        ready(&draft, "1.png", "2.png", "3.png", "4.png")
        let fifth = draft.add(name: "5.png", .success(staged("5.png")))
        #expect(fifth.state == .rejected(.tooMany(4)))
        #expect(fifth.reason == "4 files per message.")
        #expect(draft.readyFiles.count == 4)
        #expect(fifth.stagedURL == staged("5.png").url, "the caller can still clean its staged copy up")
    }

    @Test func aFileThatFailedStagingBecomesARejectedChipWithItsReason() {
        var draft = AttachmentDraft()
        let chip = draft.add(name: "clip.exe", .failure(.unsupportedType("exe")))
        #expect(chip.reason == AttachmentReject.unsupportedType("exe").reason)
        #expect(chip.stagedURL == nil)
        #expect(draft.readyFiles.isEmpty)
    }

    @Test func rejectedChipsDoNotCountTowardTheFour() {
        var draft = AttachmentDraft()
        draft.add(name: "x.exe", .failure(.unsupportedType("exe")))
        draft.add(name: "y.exe", .failure(.unsupportedType("exe")))
        ready(&draft, "1.png", "2.png", "3.png", "4.png")
        #expect(draft.readyFiles.count == 4)
    }

    @Test func removingAChipFreesItsSlotAndReturnsItForCleanup() {
        var draft = AttachmentDraft()
        ready(&draft, "1.png", "2.png", "3.png", "4.png")
        let removed = draft.remove(draft.chips[1].id)
        #expect(removed?.name == "2.png")
        #expect(draft.readyFiles.map(\.originalName) == ["1.png", "3.png", "4.png"])
        #expect(draft.add(name: "5.png", .success(staged("5.png"))).state != .rejected(.tooMany(4)))
        #expect(draft.remove(UUID()) == nil)
    }

    @Test func sendingNeedsTextAndIgnoresRejectedChips() {
        var draft = AttachmentDraft()
        draft.add(name: "x.exe", .failure(.unsupportedType("exe")))
        #expect(draft.canSend(text: "hello"), "a rejected chip never blocks a send")
        #expect(!draft.canSend(text: "   \n"))
        ready(&draft, "a.png")
        #expect(!draft.canSend(text: ""), "attachments alone aren't sent")
        #expect(draft.canSend(text: "like this"))
    }

    @Test func stagedURLsCoverEveryChipThatHoldsAFile() {
        var draft = AttachmentDraft()
        ready(&draft, "a.png")
        draft.add(name: "x.exe", .failure(.unsupportedType("exe")))
        #expect(draft.stagedURLs == [staged("a.png").url])
    }

    @Test func theNoticeShowsWhileAttachingUntilItHasBeenSeen() {
        let store = MemoryNotice()
        var draft = AttachmentDraft()
        #expect(!draft.showsNotice(store), "nothing attached, nothing to say")
        ready(&draft, "a.png")
        #expect(draft.showsNotice(store))
        store.hasSeenNotice = true
        #expect(!draft.showsNotice(store))
    }

    @Test func theNoticeIsMarkedSeenOnlyByASendThatCarriedFiles() {
        let store = MemoryNotice()
        var draft = AttachmentDraft()
        draft.markNoticeSeen(store)
        #expect(!store.hasSeenNotice, "an empty draft leaves it")
        ready(&draft, "a.png")
        draft.markNoticeSeen(store)
        #expect(store.hasSeenNotice)
    }

    @Test func theNoticeTextNamesAnthropic() {
        #expect(AttachmentDraft.noticeText == "Attachments are sent to Anthropic with your request.")
    }

    @Test func userDefaultsKeepTheNoticeFlag() {
        let defaults = UserDefaults(suiteName: "AttachmentNoticeTests-\(UUID().uuidString)")!
        let notice = UserDefaultsAttachmentNotice(defaults: defaults)
        #expect(!notice.hasSeenNotice)
        notice.hasSeenNotice = true
        #expect(UserDefaultsAttachmentNotice(defaults: defaults).hasSeenNotice)
    }
}

@Suite struct AttachmentSupportTests {
    @Test func aThreadWithTheCurrentToolsSupportsAttachments() {
        var thread = AgentThread.new(model: "m")
        thread.prefix = AgentPrefix.current
        #expect(thread.supportsAttachments)
    }

    @Test func aNewChatAndAThreadWithoutAFrozenPrefixSupportThem() {
        #expect(AgentThread.new(model: "m").supportsAttachments, "it gets the current prefix on its first send")
    }

    @Test func aThreadFrozenBeforeTheAttachmentToolsDoesNot() {
        var thread = AgentThread.new(model: "m")
        thread.prefix = AgentPrefix(system: "s", tools: AgentTools.specs.filter { $0.name != "add_to_app" && $0.name != "view_attachment" })
        #expect(!thread.supportsAttachments)
    }

    @Test func aChatThatIsntLoadedYetSupportsThem() {
        #expect(AgentThread.supportsAttachments(of: nil))
    }

    @Test func sendWaitsForFilesStillBeingStaged() {
        var draft = AttachmentDraft()
        draft.beginStaging(2)
        #expect(draft.isStaging)
        #expect(!draft.canSend(text: "hello"), "sending now would drop the files still copying in")
        draft.finishStaging(1)
        #expect(!draft.canSend(text: "hello"))
        draft.finishStaging(1)
        #expect(!draft.isStaging)
        #expect(draft.canSend(text: "hello"))
    }

    @Test func finishingMoreThanWasStartedNeverGoesNegative() {
        var draft = AttachmentDraft()
        draft.finishStaging(3)
        #expect(!draft.isStaging)
        draft.beginStaging(1)
        #expect(draft.isStaging)
    }

    @Test func aDraftWithOnlyPendingFilesIsNotEmpty() {
        var draft = AttachmentDraft()
        draft.beginStaging(1)
        #expect(!draft.isEmpty, "the chip row must stay up while a file is copying")
    }
}
