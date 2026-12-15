import Testing
import Foundation
@testable import EditRunKit

private enum FakeFailure: Error { case refused }

private struct FakeTitler: ChatTitling {
    enum Behavior: Sendable { case returns(String), throwsError, neverReturns, ignoresCancellation }
    let behavior: Behavior
    func title(prompt: String, summary: String) async throws -> String {
        switch behavior {
        case .returns(let text): return text
        case .throwsError: throw FakeFailure.refused
        case .neverReturns: try await Task.sleep(for: .seconds(1_000_000)); return "never"
        case .ignoresCancellation:
            // Suspends forever without checking for cancellation (a parked task, no CPU).
            return await withUnsafeContinuation { (_: UnsafeContinuation<String, Never>) in }
        }
    }
}

/// Never fires: the model is expected to answer first.
private let neverTimesOut: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(1_000_000)) }
/// Fires at once: the model is expected to lose the race.
private let timesOutAtOnce: @Sendable (Duration) async throws -> Void = { _ in }

@Suite struct ChatTitleGeneratorTests {
    private let prompt = "Add a settings screen with a dark mode toggle and notifications"
    private var fallback: String { ChatTitle.fallback(prompt: prompt) }

    @Test func modelTitleIsUsedWhenItSucceeds() async {
        let generator = ChatTitleGenerator(model: FakeTitler(behavior: .returns("\"Settings Screen.\"")), sleep: neverTimesOut)
        let (title, source) = await generator.title(prompt: prompt, summary: "done")
        #expect(title == "Settings Screen")
        #expect(source == .model)
    }

    @Test func modelErrorFallsBackToThePrompt() async {
        let generator = ChatTitleGenerator(model: FakeTitler(behavior: .throwsError), sleep: neverTimesOut)
        let (title, source) = await generator.title(prompt: prompt, summary: "done")
        #expect(title == fallback)
        #expect(source == .prompt)
    }

    @Test func timeoutFallsBackToThePrompt() async {
        let generator = ChatTitleGenerator(model: FakeTitler(behavior: .neverReturns), sleep: timesOutAtOnce)
        let (title, source) = await generator.title(prompt: prompt, summary: "done")
        #expect(title == fallback)
        #expect(source == .prompt)
    }

    @Test func timeoutStillFiresWhenTheModelIgnoresCancellation() async {
        let generator = ChatTitleGenerator(model: FakeTitler(behavior: .ignoresCancellation), sleep: timesOutAtOnce)
        let (_, source) = await generator.title(prompt: prompt, summary: "done")
        #expect(source == .prompt)
    }

    @Test func missingModelFallsBackToThePrompt() async {
        let generator = ChatTitleGenerator(model: nil, sleep: neverTimesOut)
        let (title, source) = await generator.title(prompt: prompt, summary: "done")
        #expect(title == fallback)
        #expect(source == .prompt)
    }

    @Test func junkModelOutputFallsBackToThePrompt() async {
        let generator = ChatTitleGenerator(model: FakeTitler(behavior: .returns(" \"…\" ")), sleep: neverTimesOut)
        let (title, source) = await generator.title(prompt: prompt, summary: "done")
        #expect(title == fallback)
        #expect(source == .prompt)
    }
}
