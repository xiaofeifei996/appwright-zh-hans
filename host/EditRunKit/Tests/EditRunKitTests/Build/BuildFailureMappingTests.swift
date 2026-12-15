import Testing
import Foundation
@testable import EditRunKit

@Suite struct BuildFailureMappingTests {
    @Test func malformedCatalogBecomesDiagnostic() throws {
        let failure = GuestBundleAssembler.Failure.catalog(.malformed(file: "Menus/Localizable.xcstrings", reason: "Unexpected end of file"))
        let diagnostics = try #require(BuildFailureMapping.diagnostics(for: failure))
        #expect(diagnostics == [Diagnostic(file: "Assets/Menus/Localizable.xcstrings", line: 0, column: 0, severity: .error,
                                           message: "Unexpected end of file")])
    }

    @Test func deviceVariationBecomesDiagnosticNamingTheKey() throws {
        let failure = GuestBundleAssembler.Failure.catalog(.unsupported(key: "tapHint", file: "Localizable.xcstrings"))
        let diagnostic = try #require(BuildFailureMapping.diagnostics(for: failure)?.first)
        #expect(diagnostic.file == "Assets/Localizable.xcstrings")
        #expect(diagnostic.message.contains("tapHint") && diagnostic.message.contains("device"))
    }

    @Test func aClashBetweenCompiledAndHandWrittenFilesNamesBoth() throws {
        let failure = GuestBundleAssembler.Failure.compiledOutputClash(catalog: "Localizable.xcstrings", output: "fr.lproj/Localizable.strings",
                                                                       existing: "fr.lproj/Localizable.strings")
        let diagnostic = try #require(BuildFailureMapping.diagnostics(for: failure)?.first)
        #expect(diagnostic.file == "Assets/Localizable.xcstrings")
        #expect(diagnostic.message.contains("fr.lproj/Localizable.strings"))
    }

    @Test func otherPackagingFailuresStayPackagingFailures() {
        #expect(BuildFailureMapping.diagnostics(for: GuestBundleAssembler.Failure.assetClashesWithBundle("Info.plist")) == nil)
        #expect(BuildFailureMapping.diagnostics(for: CocoaError(.fileWriteOutOfSpace)) == nil)
    }

    @Test func theAgentSeesItLikeACompileError() throws {
        let failure = GuestBundleAssembler.Failure.catalog(.malformed(file: "Localizable.xcstrings", reason: "\"sourceLanguage\" is missing"))
        let diagnostics = try #require(BuildFailureMapping.diagnostics(for: failure))
        let text = BuildFeedback.failure(diagnostics, source: { _ in "{\n}\n" })
        #expect(text == "Build failed with 1 error:\nAssets/Localizable.xcstrings:0:0: error: \"sourceLanguage\" is missing")
        guard case .failed(let reported) = AgentBuildMapping.result(kind: .compileFailed, diagnostics: diagnostics, message: nil) else {
            Issue.record("a compile failure reaches the agent as a failure it can fix"); return
        }
        #expect(reported == diagnostics)
    }
}
