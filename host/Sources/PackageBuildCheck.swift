#if DEBUG
import EditRunKit
import Foundation

/// Launch mode `-package-build-check`: drives the real `BuildService` with projects that use fixture packages, the way a
/// user's build would. The vendored fixtures are copied into the package source cache and pinned in `Packages.resolved`
/// (no network); each project is built cold, again unchanged, then after a source edit, and the result of each build
/// is written to `Documents/package-build-check/report.json` together with the linked guests for
/// `scripts/sim-package-build.sh` to run. Which package modules compiled is read from the per-module logs a run leaves.
enum PackageBuildCheck {
    static let flag = "-package-build-check"
    static let directoryName = "package-build-check"

    struct Row: Codable {
        let project: String
        let build: String
        let status: String
        let message: String?
        let milliseconds: Double
        let compileSkipped: Bool
        let compiledModules: [String]
    }

    struct Report: Codable {
        let rows: [Row]
        let errors: [String]
    }

    private struct Pin {
        let owner: String
        let repo: String
        let tag: String
        let fixture: String
        let products: [String]
        let dependencies: [String]
        var url: String { "https://github.com/\(owner)/\(repo)" }
    }

    private struct Case {
        let name: String
        let source: String
        let pins: [Pin]
        let roots: [String]
    }

    private static let cases = [
        Case(name: "wordkit", source: """
             import WordKit
             print("WORDKIT-OK \\(summarize("the cat and the dog and the bird").description)")
             """,
             pins: [Pin(owner: "appwright-fixtures", repo: "wordkit", tag: "1.0.0", fixture: "WordKit", products: ["WordKit"],
                        dependencies: ["https://github.com/appwright-fixtures/tallykit"]),
                    Pin(owner: "appwright-fixtures", repo: "tallykit", tag: "1.0.0", fixture: "TallyKit", products: ["TallyKit"], dependencies: [])],
             roots: ["wordkit"]),
        // RealModule needs the header-only C shim _NumericsShims, built as a generated module map.
        Case(name: "real", source: """
             import RealModule
             print("REAL-OK \\(Double.sqrt(2.0)) \\(Double.exp(1.0)) \\(Double.atan2(y: 1, x: 1)) \\(Float.pow(2, 10))")
             """,
             pins: [Pin(owner: "apple", repo: "swift-numerics", tag: "1.1.1", fixture: "swift-numerics", products: ["RealModule"], dependencies: [])],
             roots: ["swift-numerics"]),
        // A package with resources: its `Bundle.module` accessor is compiled in and its bundle is laid out in the packaged
        // app. The guest isn't run (it needs an .app around it), so the script checks the .app's layout instead.
        Case(name: "greet", source: """
             import GreetKit
             print("GREETKIT-OK \\(Greeter.greeting) \\(Greeter.localizedHello)")
             """,
             pins: [Pin(owner: "appwright-fixtures", repo: "greetkit", tag: "1.0.0", fixture: "GreetKit", products: ["GreetKit"], dependencies: [])],
             roots: ["greetkit"]),
    ]

    static func start(documents: URL) {
        Task.detached {
            let report = await run(documents: documents)
            let out = documents.appendingPathComponent(directoryName)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(report).write(to: out.appendingPathComponent("report.json"), options: .atomic)
            FileManager.default.createFile(atPath: out.appendingPathComponent("DONE").path, contents: Data())
        }
    }

    private static func run(documents: URL) async -> Report {
        let fm = FileManager.default
        let out = documents.appendingPathComponent(directoryName)
        try? fm.removeItem(at: out)
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        guard let fixtures = Bundle.main.url(forResource: "PackageFixtures", withExtension: nil) else {
            return Report(rows: [], errors: ["PackageFixtures is not in the app bundle"])
        }
        let paths = BuildPaths.live()
        let service = BuildService(paths: paths)
        let store = ProjectStore(root: paths.projectsRoot)
        let caches = paths.caches.resolvingSymlinksInPath()
        try? fm.removeItem(at: caches.appendingPathComponent("PackageBuilds-\(BuildPaths.target.rawValue)"))
        var rows: [Row] = []
        var errors: [String] = []
        var number = 9000
        for item in cases {
            do {
                try seed(item.pins, fixtures: fixtures, into: caches.appendingPathComponent("Packages"))
                let project = try store.create(name: "PkgCheck \(item.name)")
                try store.replaceSources(of: project.id, with: [(name: "main.swift", contents: item.source)])
                try resolved(item).save(to: store.directory(project.id))
                for build in ["cold", "unchanged", "after-edit"] {
                    if build == "after-edit" { try store.replaceSources(of: project.id, with: [(name: "main.swift", contents: item.source + "\n// edited\n")]) }
                    number += 1
                    let outcome = await service.build(projectID: project.id, buildNumber: number)
                    let compiled = outcome.runDirectoryURL.map(compiledModules) ?? []
                    rows.append(Row(project: item.name, build: build, status: outcome.status.rawValue, message: outcome.message,
                                    milliseconds: outcome.phases.reduce(0) { $0 + $1.milliseconds },
                                    compileSkipped: outcome.compileSkipped, compiledModules: compiled))
                    if !outcome.succeeded {
                        errors.append("\(item.name) \(build): \(outcome.status.rawValue) \(outcome.message ?? "")")
                        errors += outcome.diagnostics.prefix(5).map { "  \($0.file ?? "?"):\($0.line): \($0.message)" }
                        break
                    }
                    if build == "after-edit", let dir = outcome.runDirectoryURL {
                        try? fm.copyItem(at: dir.appendingPathComponent("out"), to: out.appendingPathComponent("\(item.name)-out"))
                        if let app = outcome.guest?.appPath { try? fm.copyItem(at: URL(fileURLWithPath: app), to: out.appendingPathComponent("\(item.name)-app")) }
                    }
                }
            } catch {
                errors.append("\(item.name): \(error)")
            }
        }
        return Report(rows: rows, errors: errors)
    }

    /// The modules a run compiled: each compile leaves a `package-<module>.log` in the run directory.
    private static func compiledModules(in runDirectory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: runDirectory.path)) ?? [])
            .filter { $0.hasPrefix("package-") && $0.hasSuffix(".log") }
            .map { String($0.dropFirst("package-".count).dropLast(".log".count)) }.sorted()
    }

    private static func resolved(_ item: Case) -> PackagesResolved {
        PackagesResolved(
            requirements: item.pins.filter { item.roots.contains($0.repo) }.map { .init(url: $0.url, version: "from: \($0.tag)") },
            pins: item.pins.map { .init(url: $0.url, tag: $0.tag, commit: nil, dependencies: $0.dependencies, products: $0.products) })
    }

    /// The store's layout and marker, written by hand: this harness stands in for a download.
    private static func seed(_ pins: [Pin], fixtures: URL, into root: URL) throws {
        let fm = FileManager.default
        for pin in pins {
            let target = root.appendingPathComponent(pin.owner).appendingPathComponent(pin.repo).appendingPathComponent(pin.tag)
            try? fm.removeItem(at: target)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: fixtures.appendingPathComponent(pin.fixture), to: target)
            try Data(#"{"commit":null}"#.utf8).write(to: target.appendingPathComponent(".complete"))
        }
    }
}
#endif
