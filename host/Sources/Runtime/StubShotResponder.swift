import Darwin
import Foundation
import notify

/// The simulator stub guest's half of the run bar's screenshot: like the real guest (`GuestShot`), it answers each
/// request file `req-<n>` in its capture folder with `req-<n>.png`, here always the same fixed picture. It wakes on the
/// host's Darwin notification and on the folder changing, and answers each `n` once.
@MainActor
final class StubShotResponder {
    private let directory: URL
    private let picture: () -> Data?
    /// Scenario hook: false makes the guest ignore requests, as a hung or failing capture does.
    private let isAnswering: () -> Bool
    /// P-11: runs a `req-<uuid>.act` request's steps (the e2e passes the real `osw_act_handle`); nil ignores them.
    private let act: ((_ directory: URL, _ token: String) -> Void)?
    private var answered = Set<String>()
    private var acted = Set<String>()
    private static let noToken: Int32 = -1
    private var token = StubShotResponder.noToken
    private var watch: DispatchSourceFileSystemObject?

    init(directory: URL, runId: String, isAnswering: @escaping () -> Bool = { true },
         picture: @escaping () -> Data? = StubLaunchScript.stubShotPNG,
         act: ((_ directory: URL, _ token: String) -> Void)? = nil) {
        self.directory = directory
        self.picture = picture
        self.isAnswering = isAnswering
        self.act = act
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        notify_register_dispatch("osw.shot.\(runId)", &token, .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.answerPending() }
        }
        let fd = open(directory.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend], queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.answerPending() } }
            source.setCancelHandler { close(fd) }
            source.resume()
            watch = source
        }
        answerPending()
    }

    func stop() {
        if token != Self.noToken { notify_cancel(token); token = Self.noToken }
        watch?.cancel()
        watch = nil
    }

    private func answerPending() {
        guard isAnswering() else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        // `req-<uuid>` exactly, as the guest reads it: a counter-style or suffixed name is not a request.
        let tokens = names.compactMap { name -> String? in
            guard name.hasPrefix("req-"), UUID(uuidString: String(name.dropFirst(4))) != nil else { return nil }
            return String(name.dropFirst(4))
        }
        for token in tokens.sorted() where answered.insert(token).inserted {
            guard let png = picture() else { continue }
            try? png.write(to: directory.appendingPathComponent("req-\(token).png"), options: .atomic)
        }
        // `req-<uuid>.act`, as GuestShot.m classifies it; the token keeps the file's own spelling.
        guard let act else { return }
        let actTokens = names.compactMap { name -> String? in
            guard name.hasPrefix("req-"), name.hasSuffix(".act") else { return nil }
            let token = String(name.dropFirst(4).dropLast(4))
            return UUID(uuidString: token) == nil ? nil : token
        }
        for token in actTokens.sorted() where acted.insert(token).inserted { act(directory, token) }
    }
}
