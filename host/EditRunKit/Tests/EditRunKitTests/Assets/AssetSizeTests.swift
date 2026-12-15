import Testing
@testable import EditRunKit

@Suite struct AssetSizeTests {
    @Test(arguments: [(0, "0 B"), (999, "999 B"), (1023, "1023 B"), (1024, "1 KB"), (4096, "4 KB"), (1536, "2 KB"),
                      (1_048_575, "1.0 MB"), (1_048_576, "1.0 MB"), (1_258_291, "1.2 MB"), (10 * 1_048_576, "10.0 MB")])
    func labelsAreDeterministic(bytes: Int, label: String) {
        #expect(AssetSize.label(bytes) == label)
    }
}
