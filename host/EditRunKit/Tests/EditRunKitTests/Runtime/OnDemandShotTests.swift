import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import EditRunKit

@MainActor
@Suite struct OnDemandShotTests {
    private let container = FileManager.default.temporaryDirectory.appendingPathComponent("ondemand-\(UUID().uuidString)")
    private let runId = UUID().uuidString
    private var directory: URL { GuestCaptureLocation.directory(container: container, runId: runId) }

    init() throws { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }

    /// A PNG that has content, or one solid colour (blank).
    private func png(blank: Bool) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: 120, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 240))
        if !blank {
            ctx.setFillColor(CGColor(red: 0, green: 0.2, blue: 0.9, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 240))
        }
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    /// A guest that answers a request after `answersAtTick` polls (nil: never), with `reply` bytes.
    final class Guest {
        var ticks = 0
        var answersAtTick: Int?
        var reply: Data?
        var requested: [String] = []
        var requestFilesSeen: [Bool] = []
        var alive = true
    }

    private func shot(_ guest: Guest, token: @escaping () -> String = { UUID().uuidString },
                      processor: any ScreenshotProcessing = ImageIOScreenshotProcessor(reencoder: FakeImageReencoder())) -> OnDemandShot {
        let directory = directory
        return OnDemandShot(
            captureDirectory: directory, processor: processor, makeToken: token,
            trigger: { token in
                guest.requested.append(token)
                guest.requestFilesSeen.append(FileManager.default.fileExists(atPath: directory.appendingPathComponent("req-\(token)").path))
            },
            isAlive: { guest.alive },
            tick: {
                guest.ticks += 1
                if let at = guest.answersAtTick, guest.ticks == at, let reply = guest.reply, let token = guest.requested.last {
                    try? reply.write(to: directory.appendingPathComponent("req-\(token).png"))
                }
            })
    }

    @Test func aCaptureThatArrivesInTimeIsReturnedAsThePNG() async throws {
        let guest = Guest(); guest.answersAtTick = 4; guest.reply = try png(blank: false)
        let result = await shot(guest).capture()
        #expect(result == .image(try png(blank: false)))
        #expect(guest.ticks == 4)
    }

    @Test func theRequestFileExistsBeforeTheTriggerFires() async throws {
        let guest = Guest(); guest.answersAtTick = 1; guest.reply = try png(blank: false)
        _ = await shot(guest).capture()
        #expect(guest.requestFilesSeen == [true])
    }

    @Test func eachCaptureAsksUnderItsOwnUnpredictableToken() async throws {
        let guest = Guest(); guest.reply = try png(blank: false)
        let shot = shot(guest)
        guest.answersAtTick = 1
        _ = await shot.capture()
        guest.ticks = 0
        _ = await shot.capture()
        #expect(guest.requested.count == 2)
        #expect(Set(guest.requested).count == 2)
        #expect(guest.requested.allSatisfy { UUID(uuidString: $0) != nil }, "a UUID, not a counter a guest could plant ahead of")
    }

    @Test func aReplyPlantedUnderAGuessableNameIsNeverAccepted() async throws {
        // A guest that wrote `req-1.png` … `req-3.png` before the tap, hoping a counter would pick one up.
        let planted = try png(blank: false)
        for n in 1...3 { try planted.write(to: directory.appendingPathComponent("req-\(n).png")) }
        let guest = Guest()   // the real guest never answers
        let result = await shot(guest).capture()
        #expect(result == .timeout)
    }

    @Test func aReplyAlreadyThereForTheTokenIsRejectedAndNothingIsTriggered() async throws {
        let token = UUID().uuidString
        try png(blank: false).write(to: directory.appendingPathComponent("req-\(token).png"))
        let guest = Guest()
        let result = await shot(guest, token: { token }).capture()
        #expect(result == .missing)
        #expect(guest.requested.isEmpty)
    }

    @Test func noAnswerWithinTheWindowIsATimeout() async {
        let guest = Guest()
        let result = await shot(guest).capture()
        #expect(result == .timeout)
        // 1.5 s at the poll interval, with nothing waited for beyond it.
        #expect(guest.ticks == OnDemandShot.timeoutMs / OnDemandShot.pollMs)
    }

    @Test func anAppThatExitedIsMissingAtOnce() async {
        let guest = Guest(); guest.alive = false
        let result = await shot(guest).capture()
        #expect(result == .missing)
        #expect(guest.ticks == 0)
    }

    @Test func aSolidScreenIsBlank() async throws {
        let guest = Guest(); guest.answersAtTick = 1; guest.reply = try png(blank: true)
        #expect(await shot(guest).capture() == .blank)
    }

    @Test func aFileThatIsNotAnImageIsMissing() async {
        let guest = Guest(); guest.answersAtTick = 1; guest.reply = Data("not an image".utf8)
        #expect(await shot(guest).capture() == .missing)
    }

    @Test func aFileThatIsALinkOutOfTheFolderIsMissing() async throws {
        let outside = container.appendingPathComponent("outside.png")
        try png(blank: false).write(to: outside)
        let guest = Guest()
        let shot = OnDemandShot(captureDirectory: directory, processor: ImageIOScreenshotProcessor(reencoder: FakeImageReencoder()),
                                trigger: { token in
            try? FileManager.default.createSymbolicLink(at: self.directory.appendingPathComponent("req-\(token).png"), withDestinationURL: outside)
        }, isAlive: { guest.alive }, tick: {})
        #expect(await shot.capture() == .missing)
        #expect(FileManager.default.fileExists(atPath: outside.path), "the link's target is never touched")
    }

    @Test func theRequestAndAnswerFilesAreRemovedAfterwards() async throws {
        let guest = Guest(); guest.answersAtTick = 1; guest.reply = try png(blank: false)
        _ = await shot(guest).capture()
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(left.isEmpty)
    }

    @Test func aDirectoryPlantedAsTheReplyIsLeftAloneAndNotRecursedInto() async throws {
        let guest = Guest()
        var planted: URL?
        let shot = OnDemandShot(captureDirectory: directory, processor: ImageIOScreenshotProcessor(reencoder: FakeImageReencoder()),
                                trigger: { token in
            let folder = self.directory.appendingPathComponent("req-\(token).png")
            try? FileManager.default.createDirectory(at: folder.appendingPathComponent("deep/er"), withIntermediateDirectories: true)
            try? Data("keep".utf8).write(to: folder.appendingPathComponent("deep/er/file"))
            planted = folder
        }, isAlive: { guest.alive }, tick: {})
        #expect(await shot.capture() == .missing)
        let folder = try #require(planted)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("deep/er/file").path))
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names == [folder.lastPathComponent], "only the request file we made is gone")
    }

    @Test func aMissingCaptureFolderIsMissing() async {
        let guest = Guest()
        let gone = OnDemandShot(captureDirectory: container.appendingPathComponent("nope/Library/Logs/Appwright/x"),
                                processor: ImageIOScreenshotProcessor(reencoder: FakeImageReencoder()),
                                trigger: { _ in }, isAlive: { guest.alive }, tick: {})
        #expect(await gone.capture() == .missing)
    }
}
