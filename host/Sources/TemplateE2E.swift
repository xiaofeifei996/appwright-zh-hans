#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-template-e2e`): every starter template is created through `ProjectStore`, built by the real
/// `ProjectBuildModel` (the real compiler and linker, including SwiftData's and Observation's macros and the SpriteKit
/// import) and launched on the stub guest. A template passes when its build succeeds with no errors, produces a guest
/// and the launch settles as `launched`. The simulator's guest is a stub, so this proves the template compiles, links and
/// packages, not that its screen behaves. Each project's Share Source zip is written beside the results
/// (`<template>-source.zip`) for the script to list with `unzip -l`.
///
/// `-template-e2e-settings swift6|release` builds every template with those build settings instead of the defaults
/// (Swift 6 with a custom flag, or Release optimization), so the log shows the frontend accepting the flags.
///
/// Writes `Documents/template-e2e/template-e2e.json` and finally `DONE`.
@MainActor
final class TemplateE2EScenario: ScriptedScenario {
    static let flag = "-template-e2e"
    static let namePrefix = "Template E2E "

    struct Entry: Codable {
        let template: String
        let files: [String]
        let succeeded: Bool
        let errors: [String]
        let hasGuest: Bool
        let launchOutcome: String?
        /// Error from writing the Share Source zip; nil when it was written.
        let sourceZipError: String?
    }

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let templates: [Entry]
    }

    let openProjectID: UUID?
    private let projects: [(template: ProjectTemplate, project: Project)]
    private let store: ProjectStore
    private let setupError: String?
    private let output: URL
    private let build: ProjectBuildModel
    private let probe: LaunchProbe
    private var didRun = false

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> TemplateE2EScenario? {
        guard args.contains(flag) else { return nil }
        return TemplateE2EScenario(store: store, output: documents.appendingPathComponent("template-e2e"), build: model)
    }

    /// The settings named by `-template-e2e-settings`; the defaults without it.
    static func settings(from args: [String]) -> BuildSettings {
        guard let i = args.firstIndex(of: "-template-e2e-settings"), i + 1 < args.count else { return .default }
        switch args[i + 1] {
        case "swift6": return BuildSettings(swiftMode: .six, customFlags: ["E2E_FLAG"])
        case "release": return BuildSettings(optimization: .release)
        default: return .default
        }
    }

    private init(store: ProjectStore, output: URL, build: ProjectBuildModel) {
        self.output = output
        self.build = build
        self.store = store
        probe = LaunchProbe(launcher: build.launcher, presents: false)
        let fm = FileManager.default
        try? fm.removeItem(at: output)
        try? fm.createDirectory(at: output, withIntermediateDirectories: true)
        for stale in store.list().projects where stale.name.hasPrefix(Self.namePrefix) { try? store.delete(stale.id) }
        do {
            let settings = Self.settings(from: CommandLine.arguments)
            projects = try ProjectTemplate.allCases.map {
                let project = try store.create(name: Self.namePrefix + $0.name, template: $0)
                return ($0, try store.setBuildSettings(project.id, settings))
            }
            openProjectID = projects.first?.project.id
            setupError = nil
        } catch {
            projects = []
            openProjectID = nil
            setupError = "\(error)"
        }
    }

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {
        guard !didRun else { return }
        didRun = true
        // A cancelled caller task would turn every settle below into a no-op: run unstructured.
        await Task { await run() }.value
    }

    private func run() async {
        try? await Task.sleep(for: UIDemo.settle)
        var entries: [Entry] = []
        for (template, project) in projects {
            let outcome = await build.build(projectID: project.id)
            try? await Task.sleep(for: UIDemo.settle)
            entries.append(Entry(
                template: template.rawValue, files: template.files.map(\.name), succeeded: outcome?.succeeded ?? false,
                errors: (outcome?.diagnostics ?? []).filter { $0.severity == .error }
                    .map { "\($0.file ?? "?"):\($0.line): \($0.message)" },
                hasGuest: outcome?.guest != nil, launchOutcome: LaunchProbe.launchOutcome(runDirectory: outcome?.runDirectory),
                sourceZipError: shareSource(of: project, template: template)))
            build.launcher.back()
            try? await Task.sleep(for: UIDemo.settle)
        }
        write(entries)
    }

    /// Writes the project's Share Source zip next to the results; returns the failure, if any.
    private func shareSource(of project: Project, template: ProjectTemplate) -> String? {
        do {
            let current = try store.load(project.id)
            try SourceArchive.write(project: current, dir: store.directory(project.id),
                                    to: output.appendingPathComponent("\(template.rawValue)-source.zip"))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func write(_ entries: [Entry]) {
        var reasons: [String] = []
        if let setupError { reasons.append("setup failed: \(setupError)") }
        if entries.count != ProjectTemplate.allCases.count { reasons.append("built \(entries.count) of \(ProjectTemplate.allCases.count) templates") }
        for entry in entries {
            if !entry.succeeded { reasons.append("\(entry.template): build failed: \(entry.errors.first ?? "no diagnostics")") }
            else if !entry.hasGuest { reasons.append("\(entry.template): no guest was produced") }
            else if entry.launchOutcome != "launched" { reasons.append("\(entry.template): launch outcome \(entry.launchOutcome ?? "none")") }
            if let error = entry.sourceZipError { reasons.append("\(entry.template): share source failed: \(error)") }
        }
        let result = Result(pass: reasons.isEmpty, reasons: reasons, device: UIDevice.current.model,
                            osVersion: ProcessInfo.processInfo.operatingSystemVersionString, templates: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("template-e2e.json")) }
        try? build.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }
}
#endif
