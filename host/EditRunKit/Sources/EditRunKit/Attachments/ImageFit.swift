import Foundation

/// How big an image may be when it goes to the model: long edge at most 1568 px, at most 1.15 megapixels.
public enum ImageFit {
    public struct Size: Equatable, Sendable {
        public let width: Int
        public let height: Int
        public init(width: Int, height: Int) { self.width = width; self.height = height }
    }

    public static let maxLongEdge = 1568
    public static let maxPixels = 1_150_000

    /// Scales down to fit both limits, keeping the aspect ratio. Never upscales; rounds down so the limits hold.
    public static func size(width: Int, height: Int) -> Size {
        guard width > 0, height > 0 else { return Size(width: max(width, 1), height: max(height, 1)) }
        let longEdge = Double(max(width, height))
        let scale = min(1, Double(maxLongEdge) / longEdge, (Double(maxPixels) / (Double(width) * Double(height))).squareRoot())
        guard scale < 1 else { return Size(width: width, height: height) }
        return Size(width: max(1, Int((Double(width) * scale).rounded(.down))),
                    height: max(1, Int((Double(height) * scale).rounded(.down))))
    }
}
