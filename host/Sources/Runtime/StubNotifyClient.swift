import Foundation
import notify

/// The simulator stub guest's half of the notification channel (P-12): like the real hook (GuestNotify.m), it writes
/// `notify-<uuid>.json` with the shipping C core, posts `osw.notify.<runId>` and waits for the host's reply.
enum StubNotifyClient {
    /// The reply's bytes, or nil when the host never answered inside `timeoutMs` or the reply was refused. The wait
    /// blocks a thread, so it runs detached, never on the main actor.
    static func send(_ request: Data, directory: URL, runId: String,
                     timeoutMs: UInt32 = UInt32(OSW_NOTIFY_DEFAULT_TIMEOUT_MS)) async -> Data? {
        await Task.detached(priority: .userInitiated) { () -> Data? in
            let token = UUID().uuidString
            let written = request.withUnsafeBytes { bytes in
                osw_notify_write_request(directory.path, token, bytes.baseAddress?.assumingMemoryBound(to: CChar.self),
                                         request.count)
            }
            guard written == 0 else { return nil }
            notify_post("osw.notify.\(runId)")
            var reply = [CChar](repeating: 0, count: Int(OSW_NOTIFY_REPLY_MAX))
            let length = osw_notify_await_reply(directory.path, token, timeoutMs, nil, nil, nil, &reply, reply.count)
            guard length > 0 else { return nil }
            return Data(reply.prefix(Int(length)).map { UInt8(bitPattern: $0) })
        }.value
    }
}
