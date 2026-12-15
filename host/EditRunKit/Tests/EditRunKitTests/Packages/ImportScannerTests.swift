import Testing
@testable import EditRunKit

@Suite struct ImportScannerTests {
    @Test func readsPlainAndAttributedImports() {
        let modules = ImportScanner.modules(in: """
        import SwiftUI
        @testable import Demo
        @_exported import Exported
        @preconcurrency import Old
        @_implementationOnly import Hidden
        public import Public
        internal import Internal
        """)
        #expect(modules == ["SwiftUI", "Demo", "Exported", "Old", "Hidden", "Public", "Internal"])
    }

    @Test func submoduleAndKindImportsNameTheTopModule() {
        let modules = ImportScanner.modules(in: "import struct Algorithms.Chain\nimport Foundation.NSURL\nimport func Darwin.sin")
        #expect(modules == ["Algorithms", "Foundation", "Darwin"])
    }

    @Test func commentsAndWordsContainingImportAreNotImports() {
        let modules = ImportScanner.modules(in: """
        // import Commented
        /* import Block
           import Block2 */
        let important = 1
        let reimport = "x"
        /// import Doc
        import Real // import Trailing
        """)
        #expect(modules == ["Real"])
    }

    @Test func importsInsideConditionalCompilationAndSameLineAreFound() {
        let modules = ImportScanner.modules(in: """
        #if canImport(UIKit)
            import UIKit
        #endif
        import A; import B
        """)
        #expect(modules == ["UIKit", "A", "B"])
    }

    @Test func manySourcesAreMerged() {
        #expect(ImportScanner.modules(in: ["import A", "import B\nimport A"]) == ["A", "B"])
    }

    @Test func aCommentOpenerInsideAStringDoesNotHideLaterImports() {
        let modules = ImportScanner.modules(in: """
        let open = "/*"
        import Foundation
        let close = "*/"
        import SwiftUI
        """)
        #expect(modules == ["Foundation", "SwiftUI"])
    }

    @Test func aLineCommentOpenerInsideAStringDoesNotEatTheRestOfTheLine() {
        #expect(ImportScanner.modules(in: "let u = \"http://x\"; import Combine") == ["Combine"])
    }

    @Test func anEscapedQuoteDoesNotEndTheString() {
        #expect(ImportScanner.modules(in: "let s = \"a \\\" /* \"\nimport Real") == ["Real"])
    }

    @Test func rawAndMultilineStringsAreSkippedAndTheirTextIsNotImports() {
        let modules = ImportScanner.modules(in: ##"""
        let raw = #"/* \#"quote */"#
        let doc = """
        import InString
        /* open
        """
        import After
        """##)
        #expect(modules == ["After"])
    }
}
