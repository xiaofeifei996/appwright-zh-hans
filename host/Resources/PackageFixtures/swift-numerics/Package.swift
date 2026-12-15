// swift-tools-version:5.9
// Trimmed from apple/swift-numerics 1.1.1 (Apache-2.0 with Runtime Library Exception): only RealModule and its
// header-only C shim target _NumericsShims, with the products and the unrelated targets removed.
import PackageDescription

let package = Package(
  name: "swift-numerics",
  products: [.library(name: "RealModule", targets: ["RealModule"])],
  targets: [
    .target(name: "RealModule", dependencies: ["_NumericsShims"]),
    .target(name: "_NumericsShims"),
  ]
)
