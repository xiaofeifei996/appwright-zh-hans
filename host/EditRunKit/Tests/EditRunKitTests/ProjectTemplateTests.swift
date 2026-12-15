import Testing
import Foundation
@testable import EditRunKit

/// The blank template as it shipped before templates became a set.
private let legacyBlankFiles: [(name: String, contents: String)] = [
    ("App.swift", """
    import SwiftUI

    @main
    struct GuestApp: App {
        var body: some Scene {
            WindowGroup { ContentView() }
        }
    }

    """),
    ("ContentView.swift", """
    import SwiftUI

    struct ContentView: View {
        @State private var count = 0

        var body: some View {
            VStack(spacing: 16) {
                Text("Hello, world!")
                Button("Tapped \\(count) times") { count += 1 }
            }
            .padding()
        }
    }

    """),
]

@Suite struct ProjectTemplateTests {
    @Test func theSetIsBlankListTimerGameInThatOrder() {
        #expect(ProjectTemplate.allCases == [.blank, .list, .timer, .game])
    }

    @Test(arguments: ProjectTemplate.allCases)
    func eachTemplateHasTwoToFourValidUniqueSwiftFiles(template: ProjectTemplate) throws {
        let files = template.files
        #expect((2...4).contains(files.count), "\(template) has \(files.count) files")
        #expect(Set(files.map(\.name)).count == files.count)
        for (index, file) in files.enumerated() {
            try ProjectStore.validateFileName(file.name, existing: files.prefix(index).map(\.name))
            #expect(!file.contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @Test(arguments: ProjectTemplate.allCases)
    func eachTemplateHasExactlyOneAppEntryPointInAppSwift(template: ProjectTemplate) {
        let entries = template.files.filter { $0.contents.contains("@main") }
        #expect(entries.map(\.name) == ["App.swift"])
        #expect(template.files.first?.name == "App.swift")
    }

    @Test(arguments: ProjectTemplate.allCases)
    func eachTemplateHasANameAndAOneLineSummary(template: ProjectTemplate) {
        #expect(!template.name.isEmpty)
        #expect(!template.summary.isEmpty && !template.summary.contains("\n"))
    }

    @Test func templateNamesAreUnique() {
        #expect(Set(ProjectTemplate.allCases.map(\.name)).count == ProjectTemplate.allCases.count)
    }

    @Test func blankIsTheLegacyTemplateByteForByte() {
        let blank = ProjectTemplate.blank.files
        #expect(blank.map(\.name) == legacyBlankFiles.map(\.name))
        #expect(blank.map(\.contents) == legacyBlankFiles.map(\.contents))
    }

    @Test func templatesThatStoreDataUseSwiftData() {
        let list = ProjectTemplate.list.files.map(\.contents).joined()
        #expect(list.contains("@Model") && list.contains("modelContainer"))
    }

    @Test func theGameIsASpriteKitSceneInASpriteView() {
        let game = ProjectTemplate.game.files.map(\.contents).joined()
        #expect(game.contains("SKScene") && game.contains("SpriteView"))
    }
}
