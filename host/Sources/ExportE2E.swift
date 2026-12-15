#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-export-e2e`): the export path against a real build, in one process
/// (`scripts/sim-export-e2e.sh`).
///
/// Script: build a project through Build & Run and launch it once (so the installed copy has been through the
/// runtime's load path), then export it twice through the same packaging code the sheet uses. Writes
/// `Documents/export-e2e/<name>.ipa` (the second export), `export-e2e.json` and finally `DONE`. The script unpacks the
/// `.ipa` and checks the Mach-O type, the plist and the icon files; this side only records what it can see.
@MainActor
final class ExportE2EScenario: ScriptedScenario {
    static let flag = "-export-e2e"
    static let projectName = "Export E2E"

    struct Result: Codable {
        var error: String?
        var projectName: String
        var bundleID: String
        var installedBuildNumber: Int?
        /// Mach-O file type of the installed executable before and after the scenario patched it the way LiveContainer
        /// does (2 = MH_EXECUTE, 6 = MH_DYLIB).
        var installedFileTypeBefore: UInt32?
        var installedFileTypeAfterPatch: UInt32?
        var ipaName: String?
        var versions: [String]
    }

    let openProjectID: UUID? = nil
    var initialTab: RootTab? { .apps }

    private let store: ProjectStore
    private let documents: URL
    private let output: URL
    private let build: ProjectBuildModel
    private let serializer = ExportSerializer()
    private var didRun = false

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> ExportE2EScenario? {
        guard args.contains(flag) else { return nil }
        return ExportE2EScenario(store: store, documents: documents, build: model)
    }

    private init(store: ProjectStore, documents: URL, build: ProjectBuildModel) {
        self.store = store
        self.documents = documents
        self.build = build
        output = documents.appendingPathComponent("export-e2e")
        try? FileManager.default.removeItem(at: output)
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    func driveHome(launcher: GuestLauncher, reload: @escaping @MainActor () -> Void) async {
        guard !didRun else { return }
        didRun = true
        // The launch's cover takes the Apps tab off screen, which cancels the caller's task; run unstructured.
        await Task { await run() }.value
    }

    private func run() async {
        try? await Task.sleep(for: UIDemo.settle)
        var result = Result(error: nil, projectName: Self.projectName, bundleID: "", installedBuildNumber: nil,
                            installedFileTypeBefore: nil, installedFileTypeAfterPatch: nil, ipaName: nil, versions: [])
        do {
            let installer = GuestInstaller(root: documents)
            for stale in store.list().projects where stale.name == Self.projectName {
                _ = try? installer.uninstall(bundleId: stale.bundleID)
                try? store.delete(stale.id)
            }
            let project = try store.create(name: Self.projectName)
            result.bundleID = project.bundleID

            await build.build(projectID: project.id)
            guard build.lastOutcome?.guest != nil else { throw E2EError("the build produced no guest package") }
            build.launcher.back()
            await waitUntil { build.launcher.isCoverOnScreen == false }
            try? await Task.sleep(for: UIDemo.settle)

            let installed = try installer.installed(bundleId: project.bundleID)
            result.installedBuildNumber = installed.buildNumber

            // The simulator never patches, but a device does: LiveContainer rewrites the installed executable to
            // MH_DYLIB. Do the same here so the export is proven to come from the pristine snapshot.
            let executable = installed.guest.appURL.appendingPathComponent(installed.executable)
            result.installedFileTypeBefore = try Self.fileType(of: executable)
            try Self.setFileType(Self.machODylib, of: executable)
            result.installedFileTypeAfterPatch = try Self.fileType(of: executable)

            var last: URL?
            for _ in 0..<2 {
                let ipa = try await ExportModel.export(project: project, store: store, installRoot: documents, serializer: serializer)
                result.versions.append(try Self.bundleVersion(inIPA: ipa))
                last = ipa
            }
            if let last {
                result.ipaName = last.lastPathComponent
                try FileManager.default.copyItem(at: last, to: output.appendingPathComponent(last.lastPathComponent))
            }
        } catch {
            result.error = "\(error)"
        }
        finish(result)
    }

    private static let machODylib: UInt32 = 6
    private static let fileTypeOffset: UInt64 = 12

    private static func fileType(of executable: URL) throws -> UInt32 {
        let handle = try FileHandle(forReadingFrom: executable)
        defer { try? handle.close() }
        try handle.seek(toOffset: fileTypeOffset)
        guard let word = try handle.read(upToCount: 4), word.count == 4 else { throw E2EError("short Mach-O header") }
        return word.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
    }

    private static func setFileType(_ type: UInt32, of executable: URL) throws {
        let handle = try FileHandle(forUpdating: executable)
        defer { try? handle.close() }
        try handle.seek(toOffset: fileTypeOffset)
        try handle.write(contentsOf: withUnsafeBytes(of: type.littleEndian) { Data($0) })
    }

    private struct E2EError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// `CFBundleVersion` out of the exported archive. Entries are stored uncompressed, so the plist's text is in the
    /// archive verbatim and a text search finds it without an unzip.
    private static func bundleVersion(inIPA ipa: URL) throws -> String {
        let data = try Data(contentsOf: ipa)
        let text = String(decoding: data, as: UTF8.self)
        guard let key = text.range(of: "<key>CFBundleVersion</key>"),
              let open = text.range(of: "<string>", range: key.upperBound..<text.endIndex),
              let close = text.range(of: "</string>", range: open.upperBound..<text.endIndex)
        else { throw E2EError("no CFBundleVersion in the archive") }
        return String(text[open.upperBound..<close.lowerBound])
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func finish(_ result: Result) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("export-e2e.json")) }
        try? build.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }
}
#endif
