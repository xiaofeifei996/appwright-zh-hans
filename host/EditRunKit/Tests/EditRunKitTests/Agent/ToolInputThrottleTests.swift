import Testing
import Foundation
@testable import EditRunKit

private func preview(_ index: Int = 2, lines: Int = 1, isFinal: Bool = false) -> ToolInputPreview {
    ToolInputPreview(index: index, tool: "write_file", name: "A.swift", tailLines: ["x"], lineCount: lines, isFinal: isFinal)
}

private final class FakeClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_000)
}

@Suite struct ToolInputThrottleTests {
    @Test func fiftyOffersTenMillisecondsApartEmitAtMostSixTimesAndTheFinalAlwaysLands() {
        let clock = FakeClock()
        var throttle = ToolInputThrottle(interval: 0.1, now: { clock.now })
        var emitted: [ToolInputPreview] = []
        for i in 0..<50 {
            if let out = throttle.offer(preview(lines: i)) { emitted.append(out) }
            clock.now.addTimeInterval(0.01)
        }
        let final = throttle.offer(preview(lines: 50, isFinal: true))
        #expect(emitted.count <= 6)
        #expect(emitted.first?.lineCount == 0, "the first preview goes out at once")
        #expect(final?.isFinal == true)
        #expect(final?.lineCount == 50)
    }

    @Test func aFinalPreviewIsNeverSuppressedEvenRightAfterAnEmit() {
        let clock = FakeClock()
        var throttle = ToolInputThrottle(interval: 0.1, now: { clock.now })
        #expect(throttle.offer(preview()) != nil)
        #expect(throttle.offer(preview(isFinal: true)) != nil)
    }

    @Test func eachBlockGetsItsFirstPreviewImmediately() {
        let clock = FakeClock()
        var throttle = ToolInputThrottle(interval: 0.1, now: { clock.now })
        #expect(throttle.offer(preview(2)) != nil)
        #expect(throttle.offer(preview(2)) == nil)
        #expect(throttle.offer(preview(5)) != nil)
    }

    @Test func aPreviewAfterTheIntervalGoesOut() {
        let clock = FakeClock()
        var throttle = ToolInputThrottle(interval: 0.1, now: { clock.now })
        _ = throttle.offer(preview())
        clock.now.addTimeInterval(0.1)
        #expect(throttle.offer(preview()) != nil)
    }
}
