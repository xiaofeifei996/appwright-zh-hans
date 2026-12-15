// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WordKit",
    products: [.library(name: "WordKit", targets: ["WordKit"])],
    dependencies: [.package(url: "https://github.com/appwright-fixtures/TallyKit", from: "1.0.0")],
    targets: [
        .target(name: "WordCore"),
        .target(name: "WordKit", dependencies: [
            "WordCore",
            .product(name: "TallyKit", package: "TallyKit"),
        ]),
    ]
)
