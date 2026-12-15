import Testing
import Foundation
@testable import EditRunKit

@Suite struct StoreDetectorTests {
    let bundleId = "studio.blackpaw.appwright.ABCDE12345"

    func detector(types: Set<String> = [], schemes: Set<String> = [],
                  probed: ProbeLog? = nil) -> StoreDetector {
        StoreDetector(bundleId: bundleId,
                      isTypeDeclared: { probed?.types.append($0); return types.contains($0) },
                      canOpen: { probed?.schemes.append($0); return schemes.contains($0) })
    }

    final class ProbeLog: @unchecked Sendable { var types: [String] = []; var schemes: [String] = [] }

    @Test func sideStoreTypeAloneDetectsSideStore() {
        #expect(detector(types: ["io.sidestore.Installed.\(bundleId)"]).detect() == .sideStore)
    }

    @Test func altStoreTypeAloneDetectsAltStore() {
        #expect(detector(types: ["io.altstore.Installed.\(bundleId)"]).detect() == .altStore)
    }

    @Test func bothTypesPreferSideStore() {
        let both: Set = ["io.sidestore.Installed.\(bundleId)", "io.altstore.Installed.\(bundleId)"]
        #expect(detector(types: both).detect() == .sideStore)
    }

    @Test func fallsBackToCanOpenWhenNoTypeIsDeclared() {
        #expect(detector(schemes: ["altstore-classic"]).detect() == .altStore)
        #expect(detector(schemes: ["sidestore"]).detect() == .sideStore)
        #expect(detector(schemes: ["altstore"]).detect() == .altStore)
    }

    @Test func installedTypeBeatsCanOpen() {
        #expect(detector(types: ["io.altstore.Installed.\(bundleId)"], schemes: ["sidestore"]).detect() == .altStore)
    }

    @Test func sideStoreSchemesAreProbedBeforeAltStoreOnes() {
        #expect(detector(schemes: ["sidestore", "altstore"]).detect() == .sideStore)
    }

    @Test func nothingDetectedIsNil() {
        #expect(detector().detect() == nil)
    }

    @Test func typeProbeUsesTheRuntimeBundleIdWithItsTeamSuffix() {
        let log = ProbeLog()
        _ = detector(probed: log).detect()
        #expect(log.types == ["io.sidestore.Installed.\(bundleId)", "io.altstore.Installed.\(bundleId)"])
    }

    @Test func importOptionsListTheDetectedStoreFirstAndFileLast() {
        #expect(StoreDetector.importOptions(detected: .altStore) == [.store(.altStore), .store(.sideStore), .file])
        #expect(StoreDetector.importOptions(detected: .sideStore) == [.store(.sideStore), .store(.altStore), .file])
        #expect(StoreDetector.importOptions(detected: nil) == [.store(.sideStore), .store(.altStore), .file])
    }
}
