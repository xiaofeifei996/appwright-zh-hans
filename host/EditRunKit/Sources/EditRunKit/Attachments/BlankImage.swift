import Foundation

/// Decides whether a downsampled screenshot shows nothing: every pixel the same colour, give or take rounding.
public enum BlankImage {
    /// Per-channel spread (0–255) still counted as one colour. Antialiasing and the colour-space conversion can shift a
    /// solid fill by a level or two; real content, even a faint divider averaged into a small sample, spreads wider.
    public static let tolerance: UInt8 = 3

    /// `rgba` holds 4 bytes per pixel. Alpha is ignored: the processor flattens onto white before sampling.
    public static func isBlank(rgba: [UInt8], tolerance: UInt8 = BlankImage.tolerance) -> Bool {
        guard rgba.count >= 4 else { return true }
        var low = [UInt8](repeating: .max, count: 3)
        var high = [UInt8](repeating: .min, count: 3)
        var index = 0
        while index + 3 < rgba.count {
            for channel in 0..<3 {
                low[channel] = min(low[channel], rgba[index + channel])
                high[channel] = max(high[channel], rgba[index + channel])
            }
            index += 4
        }
        return (0..<3).allSatisfy { high[$0] - low[$0] <= tolerance }
    }
}
