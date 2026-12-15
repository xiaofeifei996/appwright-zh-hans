import Foundation
import GuestCapture
import Testing

/// The guest side's wait for the host's reply, on a fake clock: `sleep` advances time and, once it passes `replyAtMs`,
/// the "host" writes the reply. Nothing really waits.
@Suite struct GuestNotifyReplyTests {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent("osw-notify-\(UUID().uuidString)")
    private let token = UUID().uuidString

    init() throws { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

    final class Clock {
        var nowMs: UInt64 = 0
        var replyAtMs: UInt64?
        var sleeps = 0
        let write: () -> Void
        init(replyAtMs: UInt64?, write: @escaping () -> Void) { self.replyAtMs = replyAtMs; self.write = write }
    }

    private func waitForReply(timeoutMs: UInt32 = UInt32(OSW_NOTIFY_DEFAULT_TIMEOUT_MS), replyAtMs: UInt64?,
                       reply: @escaping () throws -> Void) -> (result: Int32, text: String, clock: Clock) {
        let clock = Clock(replyAtMs: replyAtMs, write: { try? reply() })
        if replyAtMs == 0 { clock.write(); clock.replyAtMs = nil }
        var buffer = [CChar](repeating: 0, count: Int(OSW_NOTIFY_REPLY_MAX) + 1)
        let context = Unmanaged.passUnretained(clock).toOpaque()
        let result = osw_notify_await_reply(dir.path, token, timeoutMs, { ctx in
            Unmanaged<Clock>.fromOpaque(ctx!).takeUnretainedValue().nowMs
        }, { ctx, ms in
            let clock = Unmanaged<Clock>.fromOpaque(ctx!).takeUnretainedValue()
            clock.sleeps += 1
            clock.nowMs += UInt64(ms)
            if let at = clock.replyAtMs, clock.nowMs >= at { clock.write(); clock.replyAtMs = nil }
        }, context, &buffer, buffer.count)
        let text = result > 0 ? String(decoding: buffer.prefix(Int(result)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
        return (result, text, clock)
    }

    private var replyURL: URL { dir.appendingPathComponent("notify-\(token).reply") }

    @Test func aReplyJustBeforeTheDeadlineIsReturnedAndRemoved() {
        let outcome = waitForReply(replyAtMs: 9_999) { try Data(#"{"ok":true}"#.utf8).write(to: replyURL) }
        #expect(outcome.text == #"{"ok":true}"#)
        #expect(outcome.clock.nowMs <= 10_000)
        #expect(!FileManager.default.fileExists(atPath: replyURL.path))
    }

    @Test func noReplyByTheDeadlineTimesOut() {
        let outcome = waitForReply(replyAtMs: nil) { }
        #expect(outcome.result == OSW_NOTIFY_TIMEOUT)
        #expect(outcome.clock.nowMs == 10_000)
        #expect(outcome.clock.sleeps < 1_000, "polls, doesn't spin")
    }

    @Test func aReplyAfterTheDeadlineIsTooLate() {
        let outcome = waitForReply(replyAtMs: 10_001) { try Data(#"{"ok":true}"#.utf8).write(to: replyURL) }
        #expect(outcome.result == OSW_NOTIFY_TIMEOUT)
    }

    @Test func theAuthorizeWaitIsLonger() {
        let outcome = waitForReply(timeoutMs: UInt32(OSW_NOTIFY_AUTHORIZE_TIMEOUT_MS), replyAtMs: 45_000) {
            try Data(#"{"ok":true,"status":"authorized"}"#.utf8).write(to: replyURL)
        }
        #expect(outcome.text.contains("authorized"))
    }

    @Test func aSymlinkedReplyIsRefused() throws {
        let target = dir.appendingPathComponent("elsewhere")
        try Data(#"{"ok":true}"#.utf8).write(to: target)
        let outcome = waitForReply(replyAtMs: 0) { try FileManager.default.createSymbolicLink(at: replyURL, withDestinationURL: target) }
        #expect(outcome.result == OSW_NOTIFY_REFUSED)
    }

    @Test func anOversizedReplyIsRefused() {
        let outcome = waitForReply(replyAtMs: 0) { try Data(repeating: 0x20, count: Int(OSW_NOTIFY_REPLY_MAX) + 1).write(to: replyURL) }
        #expect(outcome.result == OSW_NOTIFY_REFUSED)
    }

    @Test func aDirectoryInPlaceOfTheReplyIsRefused() {
        let outcome = waitForReply(replyAtMs: 0) { try FileManager.default.createDirectory(at: replyURL, withIntermediateDirectories: false) }
        #expect(outcome.result == OSW_NOTIFY_REFUSED)
    }

    @Test func aTokenThatIsntAUUIDIsRefused() {
        var buffer = [CChar](repeating: 0, count: 64)
        #expect(osw_notify_await_reply(dir.path, "../x", 10, nil, nil, nil, &buffer, buffer.count) == OSW_NOTIFY_REFUSED)
        #expect(osw_notify_write_request(dir.path, "a/b", "{}", 2) != 0)
    }

    @Test func requestsAreWrittenWholeUnderTheirExactName() throws {
        let body = #"{"v":1,"op":"authorize"}"#
        #expect(osw_notify_write_request(dir.path, token, body, body.utf8.count) == 0)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names == ["notify-\(token).json"])
        #expect(try String(contentsOf: dir.appendingPathComponent(names[0]), encoding: .utf8) == body)
        // The same token never overwrites.
        #expect(osw_notify_write_request(dir.path, token, body, body.utf8.count) != 0)
    }

    @Test func oversizedRequestsAreNotWritten() throws {
        let body = String(repeating: "x", count: Int(OSW_NOTIFY_REQUEST_MAX) + 1)
        #expect(osw_notify_write_request(dir.path, token, body, body.utf8.count) != 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
}
