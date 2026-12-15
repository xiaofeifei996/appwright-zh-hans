// swift-tools-version:5.9
import PackageDescription
import Foundation

let package = Package(
  name: "Env",
  products: [.library(name: "Env", targets: ["Env"])],
  targets: ProcessInfo.processInfo.environment["X"] == nil ? [.target(name: "Env")] : []
)
