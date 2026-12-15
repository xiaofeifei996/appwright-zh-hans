import Testing
import Foundation
@testable import EditRunKit

@Suite struct ProjectStoreChangeHookTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
        func bump() { lock.lock(); n += 1; lock.unlock() }
    }

    private func makeStore(_ counter: Counter) -> ProjectStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ProjectStoreChangeHookTests-\(UUID().uuidString)")
        return ProjectStore(root: root, didChangeProjects: { counter.bump() })
    }

    @Test func creatingRenamingChangingTheIconAndDeletingEachNotifyOnce() throws {
        let counter = Counter()
        let store = makeStore(counter)
        let project = try store.create(name: "Alpha")
        #expect(counter.count == 1)
        _ = try store.rename(project.id, to: "Beta")
        #expect(counter.count == 2)
        _ = try store.setIcon(project.id, AppIcon(symbol: "star.fill", tint: .red))
        #expect(counter.count == 3)
        try store.delete(project.id)
        #expect(counter.count == 4)
    }

    @Test func theAgentNamingAnAutomaticProjectNotifiesButARefusedNameDoesNot() throws {
        let counter = Counter()
        let store = makeStore(counter)
        let automatic = try store.create(name: "Draft", isAutomaticName: true)
        let typed = try store.create(name: "Mine")
        #expect(counter.count == 2)
        #expect(try store.applyAgentName(automatic.id, "Fingerpaint"))
        #expect(counter.count == 3)
        #expect(try !store.applyAgentName(typed.id, "Other"))
        #expect(counter.count == 3)
    }

    @Test func failedChangesDoNotNotify() throws {
        let counter = Counter()
        let store = makeStore(counter)
        let project = try store.create(name: "Alpha")
        #expect(counter.count == 1)
        #expect(throws: (any Error).self) { try store.create(name: "   ") }
        #expect(throws: (any Error).self) { try store.rename(project.id, to: "") }
        #expect(throws: (any Error).self) { try store.rename(UUID(), to: "Gone") }
        #expect(throws: (any Error).self) { try store.delete(UUID()) }
        #expect(counter.count == 1)
    }

    @Test func changesThatLeaveTheProjectListAloneDoNotNotify() throws {
        let counter = Counter()
        let store = makeStore(counter)
        let project = try store.create(name: "Alpha")
        _ = try store.addFile(project.id, name: "Extra.swift")
        try store.saveLastLaunch(project.id, at: Date())
        #expect(counter.count == 1)
    }
}
