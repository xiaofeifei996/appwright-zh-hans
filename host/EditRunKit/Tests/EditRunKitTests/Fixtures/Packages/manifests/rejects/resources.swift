// swift-tools-version:5.9
import PackageDescription

let package = Package(
  name: "Assets",
  products: [.library(name: "Assets", targets: ["Assets"])],
  targets: [
    .target(name: "Assets", resources: [.process("Resources"), .copy("data.json")]),
  ]
)
