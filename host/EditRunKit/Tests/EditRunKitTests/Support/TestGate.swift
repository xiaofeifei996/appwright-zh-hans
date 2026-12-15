import Foundation

/// A rendezvous for tests: code under test calls `pass()` and suspends until the test calls `release()`;
/// the test can wait for the code to arrive first, so nothing relies on sleeping.
actor TestGate {
    private var isOpen = false
    private var hasArrived = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        hasArrived = true
        watchers.forEach { $0.resume() }
        watchers = []
        if isOpen { return }
        await withCheckedContinuation { held.append($0) }
    }

    func waitUntilArrived() async {
        if hasArrived { return }
        await withCheckedContinuation { watchers.append($0) }
    }

    func release() {
        isOpen = true
        held.forEach { $0.resume() }
        held = []
    }
}
