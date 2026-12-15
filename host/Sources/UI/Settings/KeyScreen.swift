import EditRunKit
import SwiftUI

/// The one key screen behind Anthropic, OpenAI, DeepSeek, OpenRouter and Brave. What differs comes from the
/// `KeyScreenSpec`; what a screen does comes from its `KeyScreenBacking`; what it shows and enables comes from
/// `KeyScreenRules`.
struct KeyScreen: View {
    let spec: KeyScreenSpec
    let backing: any KeyScreenBacking

    @State private var draft = ""
    @State private var isWorking = false
    @State private var isConfirmingRemove = false
    /// Read on appear and after a key changes, never per render.
    @State private var maskedKey: String?

    private var rules: KeyScreenRules {
        KeyScreenRules(supportsCheck: spec.supportsCheck, hasKey: backing.hasKey, draft: draft,
                       isBusy: isWorking || backing.status?.isBusy == true, noun: spec.noun)
    }

    var body: some View {
        Form {
            keySection
            Section {
                Link(destination: spec.keysURL) { Label("Get a \(spec.titleNoun)", systemImage: "arrow.up.right.square") }
            } footer: {
                Text(spec.footer)
            }
        }
        .settingsAccessibilityLayout()
        .navigationTitle(spec.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { maskedKey = backing.maskedKey() }
        .onChange(of: backing.hasKey) { maskedKey = backing.maskedKey() }
        .confirmationDialog("Remove \(spec.titleNoun)", isPresented: $isConfirmingRemove, titleVisibility: .visible) {
            Button("Remove \(spec.titleNoun)", role: .destructive) { Task { await backing.remove() } }
        } message: {
            Text(spec.removeMessage)
        }
    }

    private var keySection: some View {
        Section {
            if backing.hasKey { savedKeyRow }
            SecureField(spec.fieldLabel, text: $draft, prompt: Text(rules.prompt))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(save)
            if let message = backing.errorMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            Button("Save", action: save).disabled(!rules.canSave)
            if rules.showsCheck {
                Button("Check Key") { Task { await run { await backing.check() } } }.disabled(!rules.canCheck)
            }
            if rules.showsRemove {
                Button("Remove \(spec.titleNoun)", role: .destructive) { isConfirmingRemove = true }
            }
        }
    }

    /// The masked key with its status; the check's detail sits under it, inside the same row, so nothing shifts.
    private var savedKeyRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent {
                if let status = backing.status { RowStatusView(status: status) }
            } label: {
                Text(maskedKey ?? "••••").monospaced()
            }
            if let detail = backing.detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func save() {
        guard rules.canSave else { return }
        let pasted = draft
        Task {
            await run {
                if await backing.save(pasted) { draft = "" }
            }
            maskedKey = backing.maskedKey()
        }
    }

    private func run(_ work: () async -> Void) async {
        isWorking = true
        await work()
        isWorking = false
    }
}
