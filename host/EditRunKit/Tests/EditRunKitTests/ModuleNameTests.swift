import Testing
@testable import EditRunKit

@Suite struct ModuleNameTests {
    @Test func dropsNonIdentifierCharactersAndCamelCasesWords() {
        #expect(ModuleName.derive(projectName: "my cool-app!", reserved: []) == "MyCoolApp")
        #expect(ModuleName.derive(projectName: "  hello_world  ", reserved: []) == "HelloWorld")
    }

    @Test func keepsInnerCapitalisation() {
        #expect(ModuleName.derive(projectName: "myAPI client", reserved: []) == "MyAPIClient")
    }

    @Test func emptyOrSymbolOnlyNamesBecomeApp() {
        #expect(ModuleName.derive(projectName: "", reserved: []) == "App")
        #expect(ModuleName.derive(projectName: "🎉 !!", reserved: []) == "App")
    }

    @Test func digitLeadingNamesGetAppPrefix() {
        #expect(ModuleName.derive(projectName: "2048 game", reserved: []) == "App2048Game")
    }

    @Test func reservedSDKNamesGetAppSuffix() {
        #expect(ModuleName.derive(projectName: "SwiftUI", reserved: ["SwiftUI", "Foundation"]) == "SwiftUIApp")
        #expect(ModuleName.derive(projectName: "swiftui", reserved: ["SwiftUI"]) == "Swiftui")
    }
}
