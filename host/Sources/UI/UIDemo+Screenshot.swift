import EditRunKit
import UIKit

extension UIDemo {
    /// The demo's runs folder: where the chat sheet looks up screenshots (see `AgentDemo.kit`).
    static var runsRoot: URL { installRoot.appendingPathComponent("runs", isDirectory: true) }

    /// Stores the JPEG behind `AgentChatDemo.demoScreenshot`: a generated phone screen, so the thumbnail and the viewer
    /// have a real image to load. The blank run has no file, as in the app.
    static func seedScreenshots() {
        let ref = AgentChatDemo.demoScreenshot
        let url = runsRoot.appendingPathComponent(ref.file)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: ref.width, height: ref.height)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemBackground.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.systemTeal.setFill()
            UIBezierPath(roundedRect: CGRect(x: 24, y: 140, width: 345, height: 220), cornerRadius: 24).fill()
            let title = NSAttributedString(string: "Flashcards", attributes: [
                .font: UIFont.systemFont(ofSize: 34, weight: .bold), .foregroundColor: UIColor.label])
            title.draw(at: CGPoint(x: 24, y: 70))
            let word = NSAttributedString(string: "bonjour", attributes: [
                .font: UIFont.systemFont(ofSize: 40, weight: .semibold), .foregroundColor: UIColor.white])
            word.draw(at: CGPoint(x: 56, y: 230))
        }
        try? image.jpegData(compressionQuality: 0.85)?.write(to: url, options: .atomic)
    }
}
