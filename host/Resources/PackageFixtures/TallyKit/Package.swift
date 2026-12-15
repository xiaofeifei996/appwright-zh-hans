// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TallyKit",
    products: [.library(name: "TallyKit", targets: ["TallyCore"])],
    targets: [.target(name: "TallyCore")]
)
