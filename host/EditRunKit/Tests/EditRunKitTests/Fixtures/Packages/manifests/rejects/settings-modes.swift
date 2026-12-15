// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Modes",
  products: [.library(name: "Modes", targets: ["Modes", "Strict"])],
  targets: [
    .target(name: "Modes", swiftSettings: [
      .define("FEATURE"),
      .define("ONLY_MAC", .when(platforms: [.macOS])),
      .define("ONLY_RELEASE", .when(configuration: .release)),
      .define("ON_IOS_DEBUG", .when(platforms: [.iOS], configuration: .debug)),
      .enableUpcomingFeature("ExistentialAny"),
      .enableExperimentalFeature("BuiltinModule"),
      .swiftLanguageMode(.v5),
    ]),
    .target(name: "Strict", dependencies: [
      .target(name: "Modes"),
      .byName(name: "Helper", condition: .when(platforms: [.linux])),
      .product(name: "Algorithms", package: "swift-algorithms", condition: .when(platforms: [.iOS, .macOS])),
    ]),
  ],
  swiftLanguageModes: [.v5, .v6]
)
