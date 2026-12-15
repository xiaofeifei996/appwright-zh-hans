import Foundation
import GuestCapture
import Testing

/// `osw_resolve`, the guest's id/label matching (GuestAct.m calls it), against the e2e fixture's list screen.
@Suite struct ElementResolveTests {
    /// The element labels of the fixture's list screen, in walk order (the `[n]` of each line).
    private let listScreen = ["Groceries", "Milk", "Eggs", "Bread", "New item", "Add", "Delete all", "Delete", "Delete", ""]

    private func resolve(_ labels: [String?], id: Int32, label: String?) -> Int32 {
        let copies = labels.map { $0.map { strdup($0) } ?? nil }
        defer { copies.forEach { free($0) } }
        let pointers: [UnsafePointer<CChar>?] = copies.map { $0.map { UnsafePointer($0) } }
        return pointers.withUnsafeBufferPointer { buffer in
            if let label { return label.withCString { osw_resolve(buffer.baseAddress, buffer.count, id, $0) } }
            return osw_resolve(buffer.baseAddress, buffer.count, id, nil)
        }
    }

    @Test func theLabelAtTheIdMatches() {
        #expect(resolve(listScreen, id: 5, label: "Add") == 5)
    }

    @Test func anIdShiftedByOneResolvesByItsUniqueLabel() {
        #expect(resolve(listScreen, id: 4, label: "Add") == 5)
        #expect(resolve(listScreen, id: 6, label: "Add") == 5)
    }

    @Test func aDuplicatedLabelThatMovedIsStale() {
        #expect(resolve(listScreen, id: 6, label: "Delete") == OSW_RESOLVE_STALE)
        #expect(resolve(listScreen, id: 8, label: "Delete") == 8)   // the id still names one of them: act on it
    }

    @Test func anIdOutOfRangeWithNoMatchingLabelIsNotFound() {
        #expect(resolve(listScreen, id: 40, label: "Nope") == OSW_RESOLVE_NOT_FOUND)
        #expect(resolve(listScreen, id: 3, label: "Nope") == OSW_RESOLVE_STALE)
        #expect(resolve(listScreen, id: 40, label: "Milk") == 1)
        #expect(resolve(listScreen, id: -1, label: "Nope") == OSW_RESOLVE_NOT_FOUND)
    }

    @Test func anEmptyLabelNeverMatches() {
        #expect(resolve(listScreen, id: 9, label: "") == OSW_RESOLVE_STALE)
        #expect(resolve([nil, "A"], id: 0, label: "") == OSW_RESOLVE_STALE)
    }

    @Test func noExpectedLabelActsOnTheIdAlone() {
        #expect(resolve(listScreen, id: 4, label: nil) == 4)
        #expect(resolve(listScreen, id: 10, label: nil) == OSW_RESOLVE_NOT_FOUND)
    }

    @Test func anEmptyListResolvesNothing() {
        #expect(resolve([], id: 0, label: "Add") == OSW_RESOLVE_NOT_FOUND)
    }
}
