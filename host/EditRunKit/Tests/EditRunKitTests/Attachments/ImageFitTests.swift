import Testing
@testable import EditRunKit

@Suite struct ImageFitTests {
    private func fit(_ w: Int, _ h: Int) -> ImageFit.Size { ImageFit.size(width: w, height: h) }

    @Test func aPhoneCameraImageFitsBothLimits() {
        let size = fit(4032, 3024)
        #expect(max(size.width, size.height) <= ImageFit.maxLongEdge)
        #expect(size.width * size.height <= ImageFit.maxPixels)
    }

    @Test func aSmallImageIsNeverUpscaled() {
        #expect(fit(1000, 1000) == .init(width: 1000, height: 1000))
        #expect(fit(1, 1) == .init(width: 1, height: 1))
    }

    @Test func aWideStripIsLimitedByTheLongEdge() {
        let size = fit(8000, 100)
        #expect(size.width == ImageFit.maxLongEdge)
        #expect(size.height >= 1)
    }

    @Test func aSquareIsLimitedByThePixelCount() {
        let size = fit(1300, 1300)
        #expect(size.width < 1300)
        #expect(size.width * size.height <= ImageFit.maxPixels)
        #expect(size.width == size.height)
    }

    @Test func theAspectRatioIsKept() {
        let size = fit(3000, 2000)
        #expect(abs(Double(size.width) / Double(size.height) - 1.5) < 0.01)
    }

    @Test func everySizeOnAGridFitsBothLimitsAndKeepsAtLeastOnePixel() {
        let edges = [1, 2, 3, 50, 99, 640, 1000, 1200, 1568, 1569, 2000, 3000, 4032, 6000, 8000]
        for w in edges {
            for h in edges {
                let size = fit(w, h)
                #expect(max(size.width, size.height) <= ImageFit.maxLongEdge, "\(w)x\(h)")
                #expect(size.width * size.height <= ImageFit.maxPixels, "\(w)x\(h)")
                #expect(size.width >= 1 && size.height >= 1, "\(w)x\(h)")
                #expect(size.width <= w && size.height <= h, "\(w)x\(h)")
            }
        }
    }
}
