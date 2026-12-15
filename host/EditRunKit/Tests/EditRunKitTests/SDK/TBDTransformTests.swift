import Foundation
import Testing
@testable import EditRunKit

@Suite struct TBDTransformTests {
    private struct Vector: Decodable { let input: String; let output: String }

    @Test func matchesPythonVectors() throws {
        let vectors = try JSONDecoder().decode([Vector].self, from: SDKFixture.data("tbd-vectors", "json"))
        #expect(vectors.count >= 8)
        for v in vectors {
            let got = TBDTransform.addArm64Targets(v.input)
            #expect(Array(got.unicodeScalars) == Array(v.output.unicodeScalars), "input: \(v.input)")
        }
    }
}
