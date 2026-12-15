import Testing
import Foundation
@testable import EditRunKit

@Suite struct CustomServerFormStateTests {
    private let saved = CustomEndpointConfig(name: "Mine", baseURL: URL(string: "https://llm.example.com/v1")!, format: .openAIChat,
                                             modelID: "m1", contextWindow: 128_000, inputPerMTok: nil, outputPerMTok: nil,
                                             supportsImages: false)

    private func filledNewForm() -> CustomServerFormState {
        var form = CustomServerFormState(saved: nil)
        form.set(\.url, to: "https://llm.example.com/v1", touching: .url)
        form.set(\.modelID, to: "m1", touching: .modelID)
        return form
    }

    @Test func aNewEmptyFormIsNotDirtyAndCannotSave() {
        let form = CustomServerFormState(saved: nil)
        #expect(!form.isDirty)
        #expect(!form.canSave)
        #expect(!form.asksToDiscard)
    }

    @Test func editingAnyFieldMakesItDirty() {
        var form = CustomServerFormState(saved: saved)
        form.set(\.supportsImages, to: true)
        #expect(form.isDirty)
        var format = CustomServerFormState(saved: saved)
        format.set(\.format, to: .claudeMessages)
        #expect(format.isDirty)
    }

    @Test func aTypedKeyCountsAsDirty() {
        var form = CustomServerFormState(saved: saved)
        form.set(\.key, to: "sk-abc", touching: .key)
        #expect(form.isDirty)
    }

    @Test func editingBackToTheSavedValueIsNotDirty() {
        var form = CustomServerFormState(saved: saved)
        form.set(\.name, to: "Other", touching: .name)
        form.set(\.name, to: "Mine", touching: .name)
        #expect(!form.isDirty)
    }

    @Test func aDirtyButInvalidFormCannotSave() {
        var form = CustomServerFormState(saved: nil)
        form.set(\.name, to: "Mine", touching: .name)
        #expect(form.isDirty)
        #expect(!form.canSave)
    }

    @Test func aDirtyValidFormCanSave() {
        let form = filledNewForm()
        #expect(form.canSave)
        #expect(form.asksToDiscard)
    }

    @Test func anUnchangedSavedConfigCannotBeSavedAgain() {
        let form = CustomServerFormState(saved: saved)
        #expect(!form.canSave)
        var edited = form
        edited.set(\.modelID, to: "m2", touching: .modelID)
        #expect(edited.canSave)
    }

    @Test func aMalformedKeyBlocksSaveAndShowsAKeyError() {
        var form = filledNewForm()
        form.set(\.key, to: "has a space", touching: .key)
        #expect(!form.canSave)
        #expect(form.visibleErrors[.key] == AgentSettingsModel.malformedKeyMessage)
    }

    @Test func optionalFieldErrorsShowOnlyOnceTheUserHasEditedThem() {
        var form = filledNewForm()
        #expect(form.visibleErrors.isEmpty)
        form.set(\.contextWindow, to: "abc")  // changed without being touched through the UI
        #expect(form.visibleErrors.isEmpty)
        form.set(\.contextWindow, to: "abcd", touching: .contextWindow)
        #expect(Set(form.visibleErrors.keys) == [.contextWindow])
    }

    @Test func settingTheSameValueDoesNotTouchTheField() {
        var form = CustomServerFormState(saved: nil)
        form.set(\.url, to: "", touching: .url)
        #expect(form.visibleErrors.isEmpty)
    }

    @Test func aPresetShowsEveryError() {
        let form = CustomServerFormState(preset: CustomEndpointDraft(name: "x", url: "http://remote.example.com", modelID: "",
                                                                     contextWindow: "abc", inputPrice: "-1"))
        #expect(Set(form.visibleErrors.keys) == [.url, .modelID, .contextWindow, .inputPrice])
        #expect(!form.canSave)
    }

    @Test func serverErrorsShowUntilTheNextEdit() {
        var form = filledNewForm()
        form.record(serverErrors: [.key: "Keychain unavailable"])
        #expect(form.visibleErrors[.key] == "Keychain unavailable")
        form.set(\.name, to: "n", touching: .name)
        #expect(form.visibleErrors[.key] == nil)
    }

    @Test func markingSavedMakesTheFormCleanAgain() {
        var form = filledNewForm()
        form.markSaved(saved)
        #expect(!form.isDirty)
        #expect(!form.canSave)
        #expect(form.draft.key.isEmpty)
    }

    @Test func aSavedServerThatNeedsAttentionOpensShowingItsErrors() {
        let stale = CustomEndpointConfig(name: "Office", baseURL: URL(string: "http://203.0.113.7:11434/v1")!, format: .openAIChat,
                                         modelID: "m1", contextWindow: 128_000, inputPerMTok: nil, outputPerMTok: nil,
                                         supportsImages: false)
        let form = CustomServerFormState(saved: stale)
        #expect(Set(form.visibleErrors.keys) == [.url])
        #expect(!form.isDirty)
    }

    @Test func aValidSavedServerOpensWithoutErrors() {
        #expect(CustomServerFormState(saved: saved).visibleErrors.isEmpty)
    }

    @Test func onceDirtyEmptyRequiredFieldsShowTheirErrorsEvenIfUntouched() {
        var form = CustomServerFormState(saved: nil)
        #expect(form.visibleErrors.isEmpty)
        form.set(\.name, to: "Mine", touching: .name)
        #expect(Set(form.visibleErrors.keys) == [.url, .modelID])
        #expect(!form.canSave)
    }

    @Test func aFilledRequiredFieldShowsNoEmptyError() {
        var form = CustomServerFormState(saved: nil)
        form.set(\.url, to: "https://llm.example.com/v1", touching: .url)
        #expect(Set(form.visibleErrors.keys) == [.modelID])
    }
}
