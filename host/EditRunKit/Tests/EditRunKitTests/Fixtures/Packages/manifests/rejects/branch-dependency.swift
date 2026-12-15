// swift-tools-version:5.9
import PackageDescription

let package = Package(
  name: "Edgy",
  products: [.library(name: "Edgy", targets: ["Edgy"])],
  dependencies: [
    .package(url: "https://github.com/example/a.git", branch: "main"),
    .package(url: "https://github.com/example/b.git", revision: "abc123"),
    .package(path: "../local"),
    .package(url: "https://github.com/example/c.git", from: "1.0.0"),
  ],
  targets: [.target(name: "Edgy", dependencies: [.product(name: "A", package: "a"), .product(name: "C", package: "c")])]
)
