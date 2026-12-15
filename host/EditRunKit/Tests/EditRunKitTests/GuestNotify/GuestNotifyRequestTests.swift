import Foundation
import Testing
@testable import EditRunKit

enum GuestNotifyFixtures {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/GuestNotify"))
        return try Data(contentsOf: url)
    }
}

@Suite struct GuestNotifyRequestTests {
    private func decode(_ json: String) -> Result<GuestNotifyRequest, GuestNotifyError> {
        GuestNotifyRequest.decode(Data(json.utf8))
    }

    private func add(_ fields: String) -> String {
        #"{"v":1,"op":"add","trigger":{"interval":5,"repeats":false},"unsupported":[],"#.appending(fields).appending("}")
    }

    @Test func eachFixtureDecodesToItsOp() throws {
        #expect(GuestNotifyRequest.decode(try GuestNotifyFixtures.data("authorize")) == .success(.authorize))
        #expect(GuestNotifyRequest.decode(try GuestNotifyFixtures.data("settings")) == .success(.settings))
        #expect(GuestNotifyRequest.decode(try GuestNotifyFixtures.data("removeAll")) == .success(.removeAll))
        #expect(GuestNotifyRequest.decode(try GuestNotifyFixtures.data("remove")) == .success(.remove(ids: ["water", "standup"])))
        let interval = GuestNotificationContent(id: "water", title: "Drink water", subtitle: "Hydrate", body: "Time for a glass.",
                                                hasSound: true, badge: 1, trigger: .interval(5, repeats: false))
        #expect(GuestNotifyRequest.decode(try GuestNotifyFixtures.data("add-interval")) == .success(.add(interval)))
        let calendar = GuestNotificationContent(id: "standup", title: "", subtitle: "", body: "Standup in 5 minutes",
                                                hasSound: false, badge: nil,
                                                trigger: .calendar(GuestCalendarFields(weekday: 2, hour: 9, minute: 25), repeats: true))
        #expect(GuestNotifyRequest.decode(try GuestNotifyFixtures.data("add-calendar")) == .success(.add(calendar)))
    }

    @Test(arguments: [("attachments", "Attachments aren't supported"),
                      ("customSound", "Custom sounds aren't supported"),
                      ("category", "Notification actions and categories aren't supported"),
                      ("location", "Location triggers aren't supported"),
                      ("otherTrigger", "Only time-interval and calendar triggers are supported")])
    func unsupportedFeatureIsRejectedByName(feature: String, message: String) throws {
        let result = GuestNotifyRequest.decode(try GuestNotifyFixtures.data("unsupported-\(feature)"))
        #expect(result == .failure(.unsupported(feature)))
        #expect(GuestNotifyError.unsupported(feature).message.hasPrefix(message))
    }

    @Test func unknownUnsupportedFeatureIsStillRejected() {
        guard case .failure(.unsupported) = decode(#"{"v":1,"op":"add","id":"a","title":"t","trigger":{"interval":5,"repeats":false},"unsupported":["haptics"]}"#) else {
            Issue.record("expected unsupported"); return
        }
    }

    @Test func unknownVersionOrOpIsRejected() {
        #expect(decode(#"{"v":2,"op":"authorize"}"#) == .failure(.unsupportedVersion))
        #expect(decode(#"{"op":"authorize"}"#) == .failure(.malformed))
        #expect(decode(#"{"v":1,"op":"push"}"#) == .failure(.unknownOp))
        #expect(decode("not json") == .failure(.malformed))
        #expect(decode("[]") == .failure(.malformed))
    }

    @Test func identifierMustBeShortPrintableText() {
        #expect(decode(add(#""id":"","title":"t""#)) == .failure(.invalidID))
        #expect(decode(add(#""title":"t""#)) == .failure(.invalidID))
        #expect(decode(add(#""id":"a\nb","title":"t""#)) == .failure(.invalidID))
        #expect(decode(add(#""id":"a\u0000b","title":"t""#)) == .failure(.invalidID))
        let long = String(repeating: "a", count: 129)
        #expect(decode(add(#""id":"\#(long)","title":"t""#)) == .failure(.invalidID))
        // 128 bytes is fine, counted as UTF-8 bytes: 43 three-byte characters are 129.
        let max = String(repeating: "a", count: 128)
        #expect((try? decode(add(#""id":"\#(max)","title":"t""#)).get()) != nil)
        let wide = String(repeating: "€", count: 43)
        #expect(decode(add(#""id":"\#(wide)","title":"t""#)) == .failure(.invalidID))
    }

    @Test func removeIdentifiersAreCheckedToo() {
        #expect(decode(#"{"v":1,"op":"remove","ids":["ok","a\nb"]}"#) == .failure(.invalidID))
        #expect(decode(#"{"v":1,"op":"remove"}"#) == .failure(.malformed))
    }

    @Test func textFieldsAreCapped() {
        let t257 = String(repeating: "t", count: 257), b2049 = String(repeating: "b", count: 2049)
        #expect(decode(add(#""id":"a","title":"\#(t257)""#)) == .failure(.tooLong("title")))
        #expect(decode(add(#""id":"a","title":"t","subtitle":"\#(t257)""#)) == .failure(.tooLong("subtitle")))
        #expect(decode(add(#""id":"a","body":"\#(b2049)""#)) == .failure(.tooLong("body")))
        let t256 = String(repeating: "t", count: 256), b2048 = String(repeating: "b", count: 2048)
        #expect((try? decode(add(#""id":"a","title":"\#(t256)","subtitle":"\#(t256)","body":"\#(b2048)""#)).get()) != nil)
    }

    @Test func onlyTheDefaultSoundIsAccepted() {
        #expect(decode(add(#""id":"a","title":"t","sound":"chime.caf""#)) == .failure(.unsupported("customSound")))
    }

    @Test func addNeedsATitleOrABody() {
        #expect(decode(add(#""id":"a""#)) == .failure(.noContent))
        #expect(decode(add(#""id":"a","title":"","body":"""#)) == .failure(.noContent))
        #expect(decode(add(#""id":"a","subtitle":"only""#)) == .failure(.noContent))
    }

    @Test func addNeedsExactlyOneTrigger() {
        #expect(decode(#"{"v":1,"op":"add","id":"a","title":"t"}"#) == .failure(.invalidTrigger))
        #expect(decode(#"{"v":1,"op":"add","id":"a","title":"t","trigger":{"repeats":false}}"#) == .failure(.invalidTrigger))
        #expect(decode(#"{"v":1,"op":"add","id":"a","title":"t","trigger":{"interval":5,"calendar":{"hour":1},"repeats":false}}"#)
                == .failure(.invalidTrigger))
    }
}
