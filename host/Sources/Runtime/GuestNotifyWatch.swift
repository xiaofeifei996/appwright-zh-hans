import Darwin
import EditRunKit
import Foundation
import notify

/// Wakes a `GuestNotifyChannel` while its guest runs (P-12): on the guest's Darwin notification `osw.notify.<runId>`
/// and on the capture folder changing, as `StubShotResponder` and GuestShot do for screenshots. The folder may not
/// exist until the guest's bootstrap creates it, so until the folder watch is armed a slow timer retries it (and
/// scans); a Darwin notification that never crosses the sandbox still leaves the folder watch.
@MainActor
final class GuestNotifyWatch {
    /// How often to retry arming the folder watch (and scan) until it is armed.
    static let armRetry: Duration = .seconds(1)

    private let channel: GuestNotifyChannel
    private let directory: URL
    private static let noToken: Int32 = -1
    private var token = GuestNotifyWatch.noToken
    private var folderWatch: DispatchSourceFileSystemObject?
    private var retry: Task<Void, Never>?
    private var scanQueued = false

    init(channel: GuestNotifyChannel, directory: URL, runId: String) {
        self.channel = channel
        self.directory = directory
        notify_register_dispatch("osw.notify.\(runId)", &token, .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
        if !armFolderWatch() {
            retry = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.armRetry)
                    guard let self, !Task.isCancelled else { return }
                    self.scan()
                    if self.armFolderWatch() { return }
                }
            }
        }
        // Requests written before the watch existed.
        scan()
    }

    func stop() {
        if token != Self.noToken { notify_cancel(token); token = Self.noToken }
        folderWatch?.cancel()
        folderWatch = nil
        retry?.cancel()
        retry = nil
    }

    /// A burst of wake-ups coalesces into one scan. Scans don't wait for each other: a request still being served
    /// (authorize, while Appwright's prompt is up) mustn't hold up the next one, and each token is served only once.
    private func scan() {
        guard !scanQueued else { return }
        scanQueued = true
        let channel = channel
        Task { @MainActor [weak self] in
            self?.scanQueued = false
            await channel.scan()
        }
    }

    private func armFolderWatch() -> Bool {
        guard folderWatch == nil else { return true }
        // O_NOFOLLOW: a link the guest planted in place of its folder isn't watched (the channel refuses it anyway).
        let fd = open(directory.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scan() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        folderWatch = source
        return true
    }
}
