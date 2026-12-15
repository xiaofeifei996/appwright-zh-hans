// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "GreetKit",
    defaultLocalization: "en",
    products: [.library(name: "GreetKit", targets: ["GreetKit"])],
    targets: [.target(name: "GreetKit", resources: [.process("Resources")])]
)
