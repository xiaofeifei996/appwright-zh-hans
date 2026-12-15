import EditRunKit
import Foundation

extension UIDemo {
    /// The import scenes' scripted fetches. `import-collision` serves a Share Source export of Weather Card itself (same
    /// bundle ID); `import-report` a SwiftPM-and-Xcode repo with things to skip, rename and warn about.
    @MainActor
    static func importDemo(_ scene: Scene, store: ProjectStore) -> ImportDemo? {
        switch scene {
        case .importMenu: return ImportDemo(start: .menu)
        case .importGitHub: return ImportDemo(start: .gitHubSheet)
        case .importGitHubError:
            return ImportDemo(start: .gitHubSheetSubmitted("octo/weather-private"), gitHubText: "octo/weather-private") { _, _ in
                throw GitHubImportError.notFound(repo: "octo/weather-private", hasToken: false)
            }
        case .importCollision, .importRefused:
            guard let weather = store.list().projects.first(where: { $0.name == "Weather Card" }) else { return nil }
            let manifest = (try? JSONEncoder().encode(SharedProjectManifest(project: weather))) ?? Data()
            let refused = scene == .importRefused
            return ImportDemo(start: refused ? .gitHubThenReplace("octo/weather-card") : .gitHub("octo/weather-card"),
                              isAgentBusy: refused, fetchGitHub: ImportDemo.repo([
                "Weather Card/project.json": manifest,
                "Weather Card/ContentView.swift": Data(weatherCard.utf8),
                "Weather Card/App.swift": Data("import SwiftUI\n\n@main struct WeatherApp: App {\n    var body: some Scene { WindowGroup { ContentView() } }\n}\n".utf8),
            ]))
        case .importReport:
            let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(count: 64)
            return ImportDemo(start: .gitHub("octo/weather"), fetchGitHub: ImportDemo.repo([
                "Sources/Weather/WeatherApp.swift": Data("import SwiftUI\n\n@main struct WeatherApp: App {\n    var body: some Scene { WindowGroup { Text(\"Hi\") } }\n}\n".utf8),
                "Sources/Weather/Views/Forecast.swift": Data("struct ForecastView {}\n".utf8),
                "Sources/Weather/Models/Forecast.swift": Data("struct Forecast {}\n".utf8),
                "Sources/Weather/Resources/cities.json": Data("[]".utf8),
                "Weather/Base.lproj/Main.storyboard": Data("<document/>".utf8),
                "Weather/Info.plist": Data("<plist/>".utf8),
                "Weather/Assets.xcassets/AppIcon.appiconset/Contents.json": Data("{}".utf8),
                "docs/screenshot.png": png,
                "README.md": Data("# Weather\n".utf8),
                "LICENSE": Data("MIT\n".utf8),
            ]))
        default: return nil
        }
    }
}
