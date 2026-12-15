// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EditRunKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "EditRunKit", targets: ["EditRunKit"]),
               .library(name: "AgentActivityModel", targets: ["AgentActivityModel"])],
    dependencies: [
        // Parses fetched pages for read_page. Pinned exactly, like Runestone in host/project.yml.
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.14.5"),
    ],
    targets: [
        .target(name: "AgentActivityModel", swiftSettings: [.swiftLanguageMode(.v5)]),
        // Guest-side crash capture, plain C so LiveProcess and the macOS probe tests share it.
        .target(name: "GuestCapture"),
        // -O2 so the probe's frameless leaf is what a release guest looks like (no frame record to walk).
        .executableTarget(name: "GuestCaptureProbe", dependencies: ["GuestCapture"],
                          cSettings: [.unsafeFlags(["-O2"])]),
        // Installs the iOS SDK from a local Range server, for scripts/sdk-e2e.sh.
        .executableTarget(name: "SDKFetchE2E", dependencies: ["EditRunKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "EditRunKit", dependencies: ["AgentActivityModel", .product(name: "SwiftSoup", package: "SwiftSoup")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "EditRunKitTests", dependencies: ["EditRunKit", "GuestCapture", "GuestCaptureProbe"],
                    resources: [.copy("Fixtures")],
                    swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
