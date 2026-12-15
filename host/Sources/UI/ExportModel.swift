import EditRunKit
import Foundation
import Observation

/// Drives the export sheet: render the icons, package the pristine snapshot of the installed build off the main actor, hand back
/// the `.ipa`. The work is a closure so screenshot scenes can show any phase without packaging anything.
@MainActor @Observable
final class ExportModel {
    enum Phase: Equatable {
        case idle
        case exporting
        case failed(String)
        case ready(URL)
    }

    private(set) var phase: Phase
    @ObservationIgnored private let perform: @MainActor () async throws -> URL
    @ObservationIgnored private var task: Task<Void, Never>?

    init(phase: Phase = .idle, perform: @escaping @MainActor () async throws -> URL) {
        self.phase = phase
        self.perform = perform
    }

    var isExporting: Bool { phase == .exporting }

    func export() {
        guard !isExporting else { return }
        phase = .exporting
        task = Task {
            do {
                let url = try await perform()
                try Task.checkCancellation()
                phase = .ready(url)
            } catch is CancellationError {
                if phase == .exporting { phase = .idle }
            } catch let error as ExportError {
                phase = .failed(error.userMessage)
            } catch {
                phase = .failed(ExportError.failed(error.localizedDescription).userMessage)
            }
        }
    }

    /// Dismissing the sheet stops a running export: a job still waiting never starts, a running one stops at its next
    /// chunk and removes its partial file.
    func cancel() {
        guard isExporting else { return }
        task?.cancel()
        task = nil
        phase = .idle
    }

    // MARK: Live

    static var exportsDirectory: URL { URL.cachesDirectory.appending(path: "Exports", directoryHint: .isDirectory) }

    /// The real export for `project`, or a scripted one when a screenshot scene asks for it.
    static func make(project: Project, env: EditorEnvironment) -> ExportModel {
        if let demo = env.scenario?.exportDemo { return demo.model() }
        return ExportModel {
            try await export(project: project, store: env.store, installRoot: env.installRoot, serializer: env.exportSerializer)
        }
    }

    /// The packaging path itself, shared with the `-export-e2e` scenario, which has no `EditorEnvironment`. Icons are
    /// drawn here (`ImageRenderer` needs the main actor); everything that touches guest-owned files (reading the
    /// installed bundle's plists, walking and zipping it) runs in the serializer's job, off the main actor.
    static func export(project: Project, store: ProjectStore, installRoot: URL, serializer: ExportSerializer) async throws -> URL {
        let icons = try Dictionary(uniqueKeysWithValues: ExportIcon.files.map {
            ($0.pixels, try AppIconRenderer.pngData(for: project.icon, pixelSize: CGFloat($0.pixels)))
        })
        let projectDirectory = store.directory(project.id)
        let exportsDir = ExportCache.directory(for: project.id, in: exportsDirectory)
        let usage = ExportPlist.usageDescriptions(from: Bundle.main.infoDictionary ?? [:])
        let bundleID = project.bundleID
        let name = project.name
        return try await serializer.run {
            // The pristine snapshot, not the installed copy: LiveContainer patches that one in place (MH_DYLIB).
            let pristine: PristineApp
            do { pristine = try GuestInstaller(root: installRoot).pristine(bundleId: bundleID) }
            catch { throw ExportError.needsRebuild }
            let sequence = try ProjectStore.nextExportSequence(in: projectDirectory)
            let version = ExportVersion.bundleVersion(buildNumber: pristine.buildNumber ?? 0, exportSequence: sequence)
            let exporter = IPAExporter(exportsDir: exportsDir,
                                       icons: { pixels in
                                           guard let data = icons[pixels] else { throw ExportError.failed("missing icon") }
                                           return data
                                       },
                                       usage: usage)
            return try exporter.export(app: pristine.appURL, appName: name, bundleVersion: version)
        }
    }
}

/// Screenshot scenes: the export sheet frozen in one phase.
enum ExportDemo: Equatable {
    case idle, exporting, failed, ready

    @MainActor func model() -> ExportModel {
        switch self {
        case .idle: ExportModel { URL(fileURLWithPath: "/dev/null") }
        case .exporting: ExportModel(phase: .exporting) { URL(fileURLWithPath: "/dev/null") }
        case .ready: ExportModel(phase: .ready(URL(fileURLWithPath: "/dev/null"))) { URL(fileURLWithPath: "/dev/null") }
        case .failed: ExportModel(phase: .failed(ExportError.failed("the disk is full.").userMessage)) { URL(fileURLWithPath: "/dev/null") }
        }
    }
}
