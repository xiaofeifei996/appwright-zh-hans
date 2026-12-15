// swift-tools-version:5.9
import PackageDescription

var targets: [Target] = [.target(name: "Kit")]
#if os(iOS)
targets.append(.target(name: "Extra"))
#endif

let package = Package(
  name: "Kit",
  products: [.library(name: "Kit", targets: ["Kit"])],
  targets: targets
)
