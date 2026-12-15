import Testing
import Foundation
@testable import EditRunKit

@Suite struct HomeLaunchRunTests {
    @Test func namesTheRunByStampExecutableAndHome() {
        #expect(HomeLaunchRun.directoryName(stamp: "20261204T200000Z", executable: "Weather", bundleId: "studio.blackpaw.guest.pa1b2c3d4")
                == "20261204T200000Z-Weather-home")
    }

    @Test func fallsBackToTheBundleIdsLastComponentWithoutAnExecutable() {
        #expect(HomeLaunchRun.directoryName(stamp: "S", executable: nil, bundleId: "studio.blackpaw.guest.pa1b2c3d4")
                == "S-pa1b2c3d4-home")
    }

    @Test(arguments: ["../../evil", "a/b", "..", "", "x\u{0}y", "Wea ther", "/etc/passwd", "name\n"])
    func neverLetsAnExecutableNameEscapeTheRunsFolder(_ executable: String) {
        let name = HomeLaunchRun.directoryName(stamp: "S", executable: executable, bundleId: "studio.blackpaw.guest.pa1b2c3d4")
        #expect(!name.contains("/") && !name.contains("\0") && !name.contains("\n") && !name.contains(" "))
        #expect(!name.hasPrefix("."))
        #expect(name.hasPrefix("S-") && name.hasSuffix("-home"))
        #expect(URL(fileURLWithPath: "/runs").appendingPathComponent(name).deletingLastPathComponent().path == "/runs")
    }
}
