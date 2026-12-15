import Testing
@testable import EditRunKit

private func image(downloaded: Bool = true, bytes: Int = 269, connections: Int = 1) -> AssetsProbeEntry {
    AssetsProbeEntry(url: AssetsProbeVerdict.imageURL, downloaded: downloaded, bytes: bytes, connections: connections,
                     elapsedMilliseconds: 80, detail: downloaded ? nil : "timed out")
}
private func blocked(_ url: String, downloaded: Bool = false, connections: Int = 0) -> AssetsProbeEntry {
    AssetsProbeEntry(url: url, downloaded: downloaded, bytes: 0, connections: connections, elapsedMilliseconds: 1,
                     detail: "Download blocked")
}
private func run(_ first: AssetsProbeEntry = image(), localhost: AssetsProbeEntry? = nil) -> (pass: Bool, reasons: [String]) {
    AssetsProbeVerdict.evaluate([first, localhost ?? blocked(AssetsProbeVerdict.blockedURLs[0]),
                                 blocked(AssetsProbeVerdict.blockedURLs[1])])
}

@Suite struct AssetsProbeVerdictTests {
    @Test func theExpectedProbePasses() {
        #expect(run().pass)
    }

    @Test func failsWhenFewerAttemptsFinished() {
        #expect(!AssetsProbeVerdict.evaluate([image()]).pass)
    }

    @Test func failsWhenThePictureDidNotDownload() {
        #expect(run(image(downloaded: false, bytes: 0)).reasons.contains { $0.contains("did not download") })
    }

    @Test(arguments: [0, 100_001])
    func failsWhenThePictureSizeIsImplausible(bytes: Int) {
        #expect(!run(image(bytes: bytes)).pass)
    }

    @Test func failsWhenThePictureNeverReachedTheNetwork() {
        #expect(!run(image(connections: 0)).pass)
    }

    @Test func failsWhenALocalAddressWasFetchedOrConnectedTo() {
        let url = AssetsProbeVerdict.blockedURLs[0]
        #expect(run(localhost: blocked(url, downloaded: true)).reasons.contains { $0.contains("instead of blocked") })
        #expect(run(localhost: blocked(url, connections: 1)).reasons.contains { $0.contains("before being refused") })
    }
}
