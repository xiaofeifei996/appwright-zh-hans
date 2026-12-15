import Testing
@testable import EditRunKit

@Suite struct BlankImageTests {
    private func pixels(_ count: Int, _ rgba: (UInt8, UInt8, UInt8, UInt8)) -> [UInt8] {
        (0..<count).flatMap { _ in [rgba.0, rgba.1, rgba.2, rgba.3] }
    }

    @Test func uniformPixelsAreBlank() {
        #expect(BlankImage.isBlank(rgba: pixels(64, (255, 255, 255, 255))))
        #expect(BlankImage.isBlank(rgba: pixels(64, (12, 40, 200, 255))))
    }

    @Test func pixelsWithinTheToleranceAreBlank() {
        let wobble = pixels(32, (100, 100, 100, 255)) + pixels(32, (100 + BlankImage.tolerance, 100, 98, 255))
        #expect(BlankImage.isBlank(rgba: wobble))
    }

    @Test func aRegionOutsideTheToleranceIsNotBlank() {
        let content = pixels(60, (255, 255, 255, 255)) + pixels(4, (255 - BlankImage.tolerance - 1, 255, 255, 255))
        #expect(!BlankImage.isBlank(rgba: content))
    }

    @Test func alphaIsIgnoredBecauseTheProcessorFlattensOnWhite() {
        #expect(BlankImage.isBlank(rgba: pixels(8, (255, 255, 255, 255)) + pixels(8, (255, 255, 255, 0))))
    }

    @Test func noPixelsIsBlank() { #expect(BlankImage.isBlank(rgba: [])) }
}
