import Testing
import Foundation
@testable import EditRunKit

private let okTurn = AgentTurn(content: [.text("ok")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "m")

private func run(_ steps: [ScriptedBackend.Step], maxRetries: Int = 3, random: Double = 0,
                 sleep: @escaping @Sendable (Double) async throws -> Void) async throws -> (AgentTurn, ScriptedBackend) {
    let inner = ScriptedBackend(steps)
    let retrying = RetryingBackend(inner: inner, maxRetries: maxRetries, sleep: sleep, random: { random })
    let turn = try await retrying.turn(system: "", messages: [], tools: [], onDelta: { _ in })
    return (turn, inner)
}

/// Emits partial output, then fails once; succeeds on later calls.
private final class FlakyBackend: AgentBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
              onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        let call = lock.withLock { () -> Int in calls += 1; return calls }
        onDelta(.text("partial\(call)"))
        if call == 1 { throw AgentError.network("dropped") }
        return okTurn
    }
}

@Suite struct RetryingBackendTests {
    @Test func emitsAResetBeforeEachRetrySoPartialOutputCanBeDropped() async throws {
        let seen = Box<[AgentDelta]>([])
        let retrying = RetryingBackend(inner: FlakyBackend(), sleep: { _ in }, random: { 0 })
        _ = try await retrying.turn(system: "", messages: [], tools: [], onDelta: { d in seen.mutate { $0.append(d) } })
        #expect(seen.value == [.text("partial1"), .reset, .text("partial2")])
    }

    @Test func succeedsOnTheThirdAttemptWithExponentialBackoff() async throws {
        let sleeps = Box<[Double]>([])
        let (turn, inner) = try await run([.failure(AgentError.overloaded), .failure(AgentError.network("x")), .turn(okTurn)],
                                          sleep: { s in sleeps.mutate { $0.append(s) } })
        #expect(turn == okTurn)
        #expect(inner.requests.count == 3)
        #expect(sleeps.value == [1, 2])
    }

    @Test func afterThreeRetriesTheLastErrorPropagates() async {
        let sleeps = Box<[Double]>([])
        let inner = ScriptedBackend([.failure(AgentError.overloaded), .failure(AgentError.overloaded),
                                     .failure(AgentError.overloaded), .failure(AgentError.rateLimited(retryAfter: nil))])
        let retrying = RetryingBackend(inner: inner, sleep: { s in sleeps.mutate { $0.append(s) } }, random: { 0 })
        await #expect(throws: AgentError.rateLimited(retryAfter: nil)) {
            try await retrying.turn(system: "", messages: [], tools: [], onDelta: { _ in })
        }
        #expect(inner.requests.count == 4)
        #expect(sleeps.value == [1, 2, 4])
    }

    @Test(arguments: [AgentError.http(status: 400, body: "bad"), .unauthorized, .invalidResponse("x")])
    func nonTransientErrorsAreNotRetried(error: AgentError) async {
        let sleeps = Box<[Double]>([])
        let inner = ScriptedBackend([.failure(error), .turn(okTurn)])
        let retrying = RetryingBackend(inner: inner, sleep: { s in sleeps.mutate { $0.append(s) } }, random: { 0 })
        await #expect(throws: error) { try await retrying.turn(system: "", messages: [], tools: [], onDelta: { _ in }) }
        #expect(inner.requests.count == 1)
        #expect(sleeps.value.isEmpty)
    }

    @Test func retryAfterIsHonoured() async throws {
        let sleeps = Box<[Double]>([])
        _ = try await run([.failure(AgentError.rateLimited(retryAfter: 7)), .turn(okTurn)], random: 0.9,
                          sleep: { s in sleeps.mutate { $0.append(s) } })
        #expect(sleeps.value == [7])
    }

    @Test func absurdRetryAfterIsClamped() async throws {
        let sleeps = Box<[Double]>([])
        _ = try await run([.failure(AgentError.rateLimited(retryAfter: 1e9)), .turn(okTurn)],
                          sleep: { s in sleeps.mutate { $0.append(s) } })
        #expect(sleeps.value == [RetryingBackend.maxRetryAfter])
    }

    @Test func jitterScalesTheBackoff() async throws {
        let sleeps = Box<[Double]>([])
        _ = try await run([.failure(AgentError.overloaded), .turn(okTurn)], random: 0.5,
                          sleep: { s in sleeps.mutate { $0.append(s) } })
        #expect(sleeps.value == [1 * (1 + RetryingBackend.jitterFraction * 0.5)])
    }

    @Test func cancellationFromTheInnerBackendIsNeverRetried() async {
        let sleeps = Box<[Double]>([])
        let inner = ScriptedBackend([.failure(CancellationError()), .turn(okTurn)])
        let retrying = RetryingBackend(inner: inner, sleep: { s in sleeps.mutate { $0.append(s) } }, random: { 0 })
        await #expect(throws: AgentError.cancelled) { try await retrying.turn(system: "", messages: [], tools: [], onDelta: { _ in }) }
        #expect(inner.requests.count == 1)
        #expect(sleeps.value.isEmpty)
    }

    @Test func cancellingDuringTheBackoffSleepStopsWithoutAnotherAttempt() async {
        let inner = ScriptedBackend([.failure(AgentError.overloaded), .turn(okTurn)])
        let retrying = RetryingBackend(inner: inner, sleep: { _ in throw CancellationError() }, random: { 0 })
        await #expect(throws: AgentError.cancelled) { try await retrying.turn(system: "", messages: [], tools: [], onDelta: { _ in }) }
        #expect(inner.requests.count == 1)
    }

    @Test func aCancelledTaskIsNotRetriedEvenIfTheErrorLooksTransient() async {
        let inner = ScriptedBackend([.failure(AgentError.network("dropped")), .turn(okTurn)])
        let retrying = RetryingBackend(inner: inner, sleep: { _ in }, random: { 0 })
        let task = Task { () -> AgentTurn in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await retrying.turn(system: "", messages: [], tools: [], onDelta: { _ in })
        }
        let result = await task.result
        #expect({ if case .failure(let e) = result { return e as? AgentError == .cancelled } else { return false } }())
        #expect(inner.requests.count <= 1)
    }

    // MARK: Transient network errors

    private static func timeout() -> AgentError { .network("The request timed out.", code: URLError.timedOut.rawValue) }

    /// A clock that only moves when the injected sleep does.
    private final class FakeClock: @unchecked Sendable {
        private let lock = NSLock()
        private var elapsed = 0.0
        var sleeps: [Double] { lock.withLock { slept } }
        private var slept: [Double] = []
        func now() -> Date { lock.withLock { Date(timeIntervalSince1970: 1_000 + elapsed) } }
        func sleep(_ seconds: Double) { lock.withLock { elapsed += seconds; slept.append(seconds) } }
    }

    private func retrying(_ steps: [ScriptedBackend.Step], clock: FakeClock) -> (RetryingBackend, ScriptedBackend) {
        let inner = ScriptedBackend(steps)
        return (RetryingBackend(inner: inner, sleep: { clock.sleep($0) }, random: { 0 }, now: { clock.now() }), inner)
    }

    @Test func fourTimeoutsThenSuccessReturnsTheTurn() async throws {
        let clock = FakeClock()
        let (backend, inner) = retrying(Array(repeating: .failure(Self.timeout()), count: 4) + [.turn(okTurn)], clock: clock)
        let turn = try await backend.turn(system: "", messages: [], tools: [], onDelta: { _ in })
        #expect(turn == okTurn)
        #expect(inner.requests.count == 5)
        #expect(clock.sleeps == [1, 2, 4, 8])
    }

    @Test func backoffIsCappedAndTheElapsedBudgetEndsTheRetriesWithTheLastError() async {
        let clock = FakeClock()
        let (backend, inner) = retrying(Array(repeating: .failure(Self.timeout()), count: 100), clock: clock)
        let error = await #expect(throws: AgentError.self) {
            try await backend.turn(system: "", messages: [], tools: [], onDelta: { _ in })
        }
        #expect(error == Self.timeout())
        #expect(clock.sleeps.max() == RetryingBackend.maxNetworkBackoff)
        let total = clock.sleeps.reduce(0, +)
        #expect(total >= RetryingBackend.networkBudget - RetryingBackend.maxNetworkBackoff && total <= RetryingBackend.networkBudget)
        #expect(inner.requests.count == clock.sleeps.count + 1)
    }

    @Test func aNetworkErrorWithoutATransientCodeKeepsTheShortRetryLimit() async {
        let clock = FakeClock()
        let permanent = AgentError.network("bad certificate", code: URLError.serverCertificateUntrusted.rawValue)
        let (backend, inner) = retrying(Array(repeating: .failure(permanent), count: 10), clock: clock)
        await #expect(throws: permanent) { try await backend.turn(system: "", messages: [], tools: [], onDelta: { _ in }) }
        #expect(inner.requests.count == 4)
    }

    @Test(arguments: [URLError.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost, .dnsLookupFailed])
    func theListedURLErrorCodesAreTransient(code: URLError.Code) {
        #expect(AgentError.network("x", code: code.rawValue).isTransientNetwork)
        #expect(!AgentError.network("x", code: URLError.badURL.rawValue).isTransientNetwork)
        #expect(!AgentError.network("x").isTransientNetwork)
    }
}
