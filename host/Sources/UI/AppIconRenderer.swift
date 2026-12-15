import EditRunKit
import SwiftUI
import UIKit

/// Renders an app's icon as the PNG a Home Screen icon is made from: 1024×1024 px, opaque, no rounded corners (iOS
/// applies its own mask). Always drawn in the light appearance, so the saved image doesn't depend on the mode the
/// sheet was opened in.
@MainActor
enum AppIconRenderer {
    static let pixelSize: CGFloat = 1024

    enum RenderError: Error { case noImage, noPNG, cantWrite(Error) }

    static func pngData(for icon: AppIcon) throws -> Data { try pngData(for: icon, pixelSize: pixelSize) }

    /// Square, opaque PNG at an exact pixel size (the exported app's 120–180 px icon files use this).
    static func pngData(for icon: AppIcon, pixelSize: CGFloat) throws -> Data {
        let renderer = ImageRenderer(content: AppIconArt(icon: icon, size: pixelSize).environment(\.colorScheme, .light))
        renderer.scale = 1
        renderer.isOpaque = true
        guard let rendered = renderer.uiImage else { throw RenderError.noImage }
        // Redraw into an opaque context so the PNG has no alpha channel at all, not just an all-255 one.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: pixelSize, height: pixelSize)
        let flattened = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            rendered.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = flattened.pngData() else { throw RenderError.noPNG }
        return data
    }

    /// Writes `<App Name>.png` into a fresh folder (so the shared file has exactly that name) and returns its URL.
    /// The caller removes the folder with `discard` when the sheet goes away.
    static func writePNG(for icon: AppIcon, appName: String, in parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let data = try pngData(for: icon)
        let folder = parent.appendingPathComponent("AddToHomeScreen-\(UUID().uuidString)", isDirectory: true)
        let file = folder.appendingPathComponent(AppIconExport.fileName(forApp: appName))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            throw RenderError.cantWrite(error)
        }
        return file
    }

    static func discard(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
}
