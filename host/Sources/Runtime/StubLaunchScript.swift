import EditRunKit
import Foundation
import UIKit

/// What a simulator stub guest does on one launch, so the host's crash read path runs without a device: output
/// it "prints", and optionally how it dies. The files it leaves are in the guest's real capture format.
struct StubLaunchScript: Sendable {
    enum Crash: Sendable {
        case signal(Int32, name: String, frames: [String])
        /// An uncaught exception: the exception record, then the SIGABRT record LiveContainer's handler produces.
        case exception(name: String, reason: String, frames: [String])
    }

    var output: [String] = []
    var crash: Crash?
    /// How long after the first scene the guest dies, when `crash` is set.
    var crashDelay: Duration = .milliseconds(300)
    /// P-12: notification requests (the wire format's JSON) the guest sends as soon as it starts, in order, each after
    /// the previous one's reply, as the real hook does.
    var notifyRequests: [Data] = []

    /// The element tree the stub guest "sees", in the guest's `tree.txt` format.
    static let stubTree = """
    screen 393x852
    [0] Text "Groceries" 16,59,361,41
      [1] Button "Add" 329,59,44,44 control
    """

    /// Writes a fixed `tree.txt` and a non-blank `shot.png` (two colours, generated), the way the guest does when asked.
    /// `shot.png` goes last, so its presence means both files are complete.
    static func writeShotFiles(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(stubTree.utf8).write(to: directory.appendingPathComponent("tree.txt"))
        try? stubShotPNG()?.write(to: directory.appendingPathComponent("shot.png"), options: .atomic)
    }

    /// The fixed picture the stub guest "sees": non-blank (two colours), the same bytes every time.
    static func stubShotPNG() -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 393, height: 852), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 393, height: 852))
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 16, y: 59, width: 361, height: 41))
        }
        return image.pngData()
    }

    /// Writes `output.log` and `crash.txt` into `directory`, as the guest's capture would have by the time it died.
    func writeCaptureFiles(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let log = output.map { $0 + "\n" }.joined()
        try? Data(log.utf8).write(to: directory.appendingPathComponent(GuestCaptureLocation.logFileName))
        guard let crash else { return }
        let abort = GuestCrashRecordWriter.signalRecord(signal: 6, name: "SIGABRT", frames: ["0 libsystem_kernel.dylib 0x1 __pthread_kill + 8"])
        let record: String = switch crash {
        case .signal(let number, let name, let frames):
            GuestCrashRecordWriter.signalRecord(signal: number, name: name, frames: frames)
        case .exception(let name, let reason, let frames):
            GuestCrashRecordWriter.exceptionRecord(name: name, reason: reason, frames: frames) + abort
        }
        try? Data(record.utf8).write(to: directory.appendingPathComponent(GuestCaptureLocation.crashFileName))
    }
}
