import EditRunKit
import SwiftUI

/// One iOS SDK version: get it from Apple (or a Mac), watch the download, recover from a failure, or see, make
/// default, re-download and delete what's installed. Pushed from the list, and shown alone for the default version in
/// the first-launch sheet and the welcome flow (`ownsPrompts`), where nothing else raises the sign-in sheet.
struct SDKVersionView: View {
    let version: String
    var ownsPrompts = false

    @Environment(SDKLibrary.self) private var library
    @Environment(\.openURL) private var openURL
    @State private var isConfirmingDelete = Self.opensDeleteDialog
    @State private var isConfirmingCancel = false

    /// Screenshot scene: opens with the delete confirmation showing.
    private static var opensDeleteDialog: Bool {
        #if DEBUG
        SettingsDemoScenario.fromLaunchArguments(DebugLaunch.arguments)?.scene == .sdkDeleteUsed
        #else
        false
        #endif
    }

    private var entry: SDKLibrary.Entry? { library.entry(version) }
    private var model: SDKSetupModel? { entry?.model }

    var body: some View {
        Group {
            if let model {
                Form { sections(model) }
                    // An alert, not a confirmation dialog: iOS shows a dialog as an anchored card without its Cancel button.
                    .alert("Delete the iOS \(version) SDK?", isPresented: $isConfirmingDelete) {
                        Button("Delete", role: .destructive) { try? library.delete(version) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(deleteMessage)
                    }
                    .alert("Cancel the download?", isPresented: $isConfirmingCancel) {
                        Button("Cancel download", role: .destructive, action: model.cancel)
                        Button("Keep downloading", role: .cancel) {}
                    } message: {
                        Text("What has downloaded so far will be deleted.")
                    }
            } else {
                ContentUnavailableView("iOS \(version) isn't available", systemImage: "shippingbox",
                                       description: Text("This version of Appwright can't download that SDK."))
            }
        }
        .settingsAccessibilityLayout()
        .navigationTitle("iOS \(version)")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(PromptsIfOwned(owns: ownsPrompts))
    }

    @ViewBuilder private func sections(_ model: SDKSetupModel) -> some View {
        switch model.phase {
        case .missing: getSections(model, outdated: nil)
        case .outdated(let installed): getSections(model, outdated: installed)
        case let .downloading(completed, total, isPaused): downloadSections(model, completed: completed, total: total, isPaused: isPaused)
        case let .importing(completed, total): importSection(completed: completed, total: total)
        case .failed(let problem): failureSections(model, problem)
        case let .installed(installed, bytes): installedSections(model, version: installed, bytes: bytes)
        }
    }

    // MARK: Get

    @ViewBuilder private func getSections(_ model: SDKSetupModel, outdated installed: String?) -> some View {
        Section {
            SDKHeader(title: "Get the iOS \(version) SDK",
                      message: "Appwright builds your apps with Apple's iOS SDK. Download it from Apple with your Apple ID. A free one works.")
        }
        if let installed {
            Section {
                Label {
                    Text("The installed iOS \(installed) SDK doesn't match this version of Appwright. Get the new one to keep building.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
        }
        Section {
            LabeledContent("Download", value: SDKSizes.text(model.sizes?.download))
            LabeledContent("Free storage needed", value: SDKSizes.text(model.sizes?.freeNeeded))
        } footer: {
            Text("Until an SDK is installed, you can browse and edit projects, but not build or run them.")
        }
        Section {
            Button(action: model.startDownload) { Label("Sign in with Apple ID", systemImage: "person.crop.circle") }
        } footer: {
            Text("Appwright reads only Apple's download session from the sign-in page and keeps it in memory. It's never saved.")
        }
        Section {
            Button(action: library.chooseFile) { Label("Import from a Mac", systemImage: "laptopcomputer.and.arrow.down") }
        } footer: {
            Text("On a Mac with Xcode \(version), run make-sdk-slice.py with --zip, then choose the zip here.")
        }
    }

    // MARK: Download

    @ViewBuilder private func downloadSections(_ model: SDKSetupModel, completed: Int, total: Int, isPaused: Bool) -> some View {
        Section {
            SDKProgressRow(title: isPaused ? "Paused" : "Downloading", completed: completed, total: total)
        } footer: {
            Text("Keep Appwright open while it downloads. If it stops, it continues from where it left off.")
        }
        Section {
            if isPaused {
                Button(action: model.resume) { Label("Resume", systemImage: "play.fill") }
            } else {
                Button(action: model.pause) { Label("Pause", systemImage: "pause.fill") }
            }
            Button(role: .destructive) { isConfirmingCancel = true } label: { Label("Cancel download", systemImage: "xmark").foregroundStyle(.red) }
        }
    }

    private func importSection(completed: Int, total: Int) -> some View {
        Section {
            SDKProgressRow(title: "Importing", completed: completed, total: total)
        } footer: {
            Text("Every file is checked against Apple's iOS \(version) SDK.")
        }
    }

    // MARK: Failure

    @ViewBuilder private func failureSections(_ model: SDKSetupModel, _ problem: SDKProblem) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text(problem.title)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.headline)
                Text(problem.message).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
        Section {
            switch problem.action {
            case .signIn: Button { model.perform(.signIn) } label: { Label("Sign in with Apple ID", systemImage: "person.crop.circle") }
            case .openAgreement(let url):
                Button { openURL(url) } label: { Label("Open the agreement", systemImage: "arrow.up.right.square") }
                Button(action: model.startDownload) { Label("Try again", systemImage: "arrow.clockwise") }
            case .retry: Button(action: model.startDownload) { Label("Try again", systemImage: "arrow.clockwise") }
            case .chooseFile: Button(action: library.chooseFile) { Label("Choose another zip", systemImage: "doc.zipper") }
            case .none: EmptyView()
            }
            Button(action: model.dismissFailure) { Label("Start over", systemImage: "arrow.uturn.backward") }
        }
    }

    // MARK: Installed

    @ViewBuilder private func installedSections(_ model: SDKSetupModel, version installed: String?, bytes: Int) -> some View {
        let isDefault = version == library.defaultVersion
        Section {
            LabeledContent("Version", value: installed.map { "iOS \($0)" } ?? "Included in this build")
            if bytes > 0 { LabeledContent("Size", value: SDKSizes.text(bytes)) }
            if isDefault {
                LabeledContent("Default") { Image(systemName: "checkmark").accessibilityLabel("Yes") }
            }
        } footer: {
            Text(isDefault ? "New projects use this SDK. It came from Apple and stays on this iPhone."
                           : "It came from Apple and stays on this iPhone.")
        }
        if !isDefault {
            Section {
                Button { try? library.makeDefault(version) } label: { Label("Make default", systemImage: "checkmark.circle") }
            } footer: {
                Text("New projects will use iOS \(version). Existing projects keep their SDK.")
            }
        }
        if installed != nil { manageSection(model, isDefault: isDefault) }
    }

    private func manageSection(_ model: SDKSetupModel, isDefault: Bool) -> some View {
        let isDefaultLocked = isDefault && library.installedVersions.count > 1
        let isDisabled = model.isBuildRunning || library.isBuildRunning || isDefaultLocked
        return Section {
            Button(action: model.redownload) { Label("Re-download", systemImage: "arrow.down.circle") }
            Button(role: .destructive) { isConfirmingDelete = true } label: {
                Label("Delete", systemImage: "trash").foregroundStyle(isDisabled ? Color.secondary : .red)
            }
            .disabled(isDisabled)
        } footer: {
            if isDefaultLocked {
                Text("Choose another default first.")
            } else if library.isBuildRunning {
                Text("You can delete the SDK once the current build finishes.")
            }
        }
    }

    private var deleteMessage: String {
        let used = SDKChoices.usedByText(library.usedBy(version))
        let consequence = used == nil ? "Building with iOS \(version) stays off until you get the SDK again."
                                      : "Those projects ask to download it again the next time you build."
        return [used, consequence].compactMap { $0 }.joined(separator: "\n")
    }
}

private struct PromptsIfOwned: ViewModifier {
    let owns: Bool

    func body(content: Content) -> some View {
        if owns { content.sdkPrompts() } else { content }
    }
}
