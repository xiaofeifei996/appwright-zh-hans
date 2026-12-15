import Foundation
import Testing
@testable import EditRunKit

/// Serves two one-library packages; `b`'s archive download waits at `gate`.
private final class GatedSource: PackageSource, @unchecked Sendable {
    let gate: TestGate
    init(gate: TestGate) { self.gate = gate }

    private func files(_ name: String) -> [String: String] {
        ["Package.swift": """
         // swift-tools-version:5.9
         import PackageDescription
         let package = Package(name: "\(name)", products: [.library(name: "\(name)", targets: ["\(name)"])], targets: [.target(name: "\(name)")])
         """, "Sources/\(name)/\(name).swift": "public let v = 1\n"]
    }

    func tags(of identity: PackageIdentity) async throws -> [PackageTag] {
        [PackageTag(name: "1.0.0", version: SemanticVersion(1, 0, 0), commit: nil)]
    }

    func archive(of identity: PackageIdentity, tag: PackageTag, to file: URL) async throws {
        if identity.repo == "b" { await gate.pass() }
        try Data(FakePackageSource.archive(files(identity.repo), root: "\(identity.repo)-1.0.0")).write(to: file)
    }
}

@Suite struct PackageManagerConcurrencyTests {
    @Test func removeCannotRunInsideAnAddThatWouldPutThePackageBack() async throws {
        let root = try makeScratchDirectory()
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let gate = TestGate()
        let manager = PackageManager(projectDirectory: project, source: GatedSource(gate: gate),
                                     store: PackageSourceStore(root: root.appendingPathComponent("Packages")))
        _ = try await manager.add(url: "https://github.com/o/a", version: nil)

        let adding = Task { try await manager.add(url: "https://github.com/o/b", version: nil) }
        await gate.waitUntilArrived()   // `b` is mid-download, holding what it read of the pins
        await #expect(throws: PackageManagerError.self) { try await manager.remove(name: "a") }
        await gate.release()
        _ = try await adding.value

        #expect(try await manager.list().map(\.name).sorted() == ["a", "b"])
    }
}
