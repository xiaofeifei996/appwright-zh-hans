import Testing
import Foundation
@testable import EditRunKit

private let fetched = Date(timeIntervalSince1970: 1_800_000_000)

@Suite struct SettingsRowStatusTests {
    // MARK: Provider rows, one per spec table row

    @Test func noKeyReadsAddKey() {
        #expect(RowStatus.provider(.noKey) == RowStatus(text: "Add Key", tone: .secondary))
    }

    @Test func savedKeyNeverCheckedReadsNotChecked() {
        #expect(RowStatus.provider(.unchecked) == RowStatus(text: "Not Checked", tone: .secondary))
    }

    @Test func validKeyWithAListReadsTheModelCount() {
        #expect(RowStatus.provider(.valid(count: 42, fetchedAt: fetched)) == RowStatus(text: "42 models", tone: .secondary))
        #expect(RowStatus.provider(.valid(count: 1, fetchedAt: fetched)).text == "1 model")
    }

    @Test func validKeyWithoutAListReadsReady() {
        #expect(RowStatus.provider(.valid(count: 0, fetchedAt: fetched)) == RowStatus(text: "Ready", tone: .secondary))
    }

    @Test func rejectedKeyIsCriticalWithAnIcon() {
        let status = RowStatus.provider(.invalid)
        #expect(status.text == "Key Rejected")
        #expect(status.tone == .critical)
        #expect(status.symbol == "xmark.octagon.fill")
    }

    @Test func offlineWithACachedListSaysSo() {
        #expect(RowStatus.provider(.offline(count: 12, fetchedAt: fetched, reason: "x")) == RowStatus(text: "12 models, offline", tone: .secondary))
        #expect(RowStatus.provider(.offline(count: 1, fetchedAt: fetched, reason: "x")).text == "1 model, offline")
    }

    @Test func checkingShowsASpinnerAndFailureAWarning() {
        let checking = RowStatus.provider(.checking)
        #expect(checking.text == "Checking…")
        #expect(checking.isBusy)
        let failed = RowStatus.provider(.failed("boom"))
        #expect(failed.text == "Check Failed")
        #expect(failed.tone == .warning)
        #expect(failed.symbol == "exclamationmark.triangle.fill")
    }

    // MARK: Anthropic

    @Test func anthropicFollowsTheKeyAndTheLastTest() {
        #expect(RowStatus.anthropic(hasKey: false, testState: .idle).text == "Add Key")
        #expect(RowStatus.anthropic(hasKey: true, testState: .idle).text == "Not Checked")
        #expect(RowStatus.anthropic(hasKey: true, testState: .valid).text == "Ready")
        #expect(RowStatus.anthropic(hasKey: true, testState: .invalid) == RowStatus.provider(.invalid))
        #expect(RowStatus.anthropic(hasKey: true, testState: .testing) == RowStatus.provider(.checking))
        #expect(RowStatus.anthropic(hasKey: true, testState: .failed("x")) == RowStatus.provider(.failed("x")))
    }

    // MARK: Custom server

    private func config(url: String = "https://llm.example.com/v1") -> CustomEndpointConfig {
        CustomEndpointConfig(name: "Mine", baseURL: URL(string: url)!, format: .openAIChat, modelID: "m",
                             contextWindow: 128_000, inputPerMTok: nil, outputPerMTok: nil, supportsImages: false)
    }

    @Test func noCustomServerHasNoStatus() {
        #expect(RowStatus.customServer(config: nil, status: .noKey) == nil)
    }

    @Test func customServerUsesTheProviderRowsWhenItsSettingsAreValid() {
        let status = RowStatus.customServer(config: config(), status: .valid(count: 3, fetchedAt: fetched))
        #expect(status == RowStatus(text: "3 models", tone: .secondary))
        #expect(RowStatus.customServer(config: config(), status: .invalid)?.text == "Key Rejected")
    }

    @Test func customServerWhoseSavedSettingsNoLongerValidateNeedsAttention() {
        let status = RowStatus.customServer(config: config(url: "http://insecure.example.com/v1"), status: .unchecked)
        #expect(status?.text == "Needs Attention")
        #expect(status?.tone == .warning)
        #expect(status?.symbol == "exclamationmark.triangle.fill")
    }

    // MARK: Tools and device

    @Test func webSearchIsOnWithAKey() {
        #expect(RowStatus.webSearch(hasKey: true) == RowStatus(text: "On", tone: .secondary))
        #expect(RowStatus.webSearch(hasKey: false) == RowStatus(text: "Add Key", tone: .secondary))
    }

    @Test func signingIsReadyOnlyWithACertificateAndTheRuntime() {
        #expect(RowStatus.signing(hasCertificate: true, isRuntimeInstalled: true) == RowStatus(text: "Ready", tone: .secondary))
        for (cert, runtime) in [(true, false), (false, true), (false, false)] {
            let status = RowStatus.signing(hasCertificate: cert, isRuntimeInstalled: runtime)
            #expect(status.text == "Needs Setup")
            #expect(status.tone == .warning)
            #expect(status.symbol != nil)
        }
    }
}
