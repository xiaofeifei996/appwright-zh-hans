// swift-tools-version:5.9
import PackageDescription

let package = Package(
  name: "CKit",
  products: [.library(name: "CKit", targets: ["CKit"])],
  targets: [
    .target(name: "CKit", publicHeadersPath: "include", cSettings: [.headerSearchPath("internal")]),
    .target(name: "SwiftSide", dependencies: ["CKit"]),
  ]
)
