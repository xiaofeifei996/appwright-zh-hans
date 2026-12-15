// swift-tools-version:5.9
import PackageDescription
import CompilerPluginSupport

let package = Package(
  name: "Mixed",
  products: [
    .library(name: "Lib", targets: ["Lib"]),
    .library(name: "Binary", targets: ["Frame"]),
  ],
  dependencies: [.package(url: "https://github.com/apple/swift-syntax.git", from: "509.0.0")],
  targets: [
    .target(name: "Lib", dependencies: ["LibMacros"]),
    .macro(name: "LibMacros", dependencies: [.product(name: "SwiftSyntaxMacros", package: "swift-syntax")]),
    .binaryTarget(name: "Frame", url: "https://example.com/Frame.xcframework.zip", checksum: "abc"),
    .systemLibrary(name: "CSqlite", pkgConfig: "sqlite3"),
    .plugin(name: "Gen", capability: .buildTool()),
    .executableTarget(name: "tool", dependencies: ["Lib"]),
    .target(name: "Flagged", swiftSettings: [.unsafeFlags(["-Ounchecked"]), .interoperabilityMode(.Cxx)]),
  ]
)
