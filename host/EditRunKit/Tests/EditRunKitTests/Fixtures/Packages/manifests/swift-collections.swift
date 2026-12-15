// swift-tools-version:6.4
import PackageDescription

let _traits: Set<Trait> = [
  .default(enabledTraits: []),
  .trait(name: "UnstableContainersPreview", description: "Enables source-unstable components."),
]

let defines: [SwiftSetting] = [
  .define("COLLECTIONS_SINGLE_MODULE", .when(configuration: .release)),
]

let availabilityMacros: KeyValuePairs<String, String> = [
  "SwiftStdlib 5.8": "macOS 13.3, iOS 16.4, watchOS 9.4, tvOS 16.4",
]

let extraSettings: [SwiftSetting] = [
  .strictMemorySafety(),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableExperimentalFeature("BuiltinModule"),
]

let _baseSettings: [SwiftSetting] = (
  defines
  + availabilityMacros.map { name, value in
      .enableExperimentalFeature("AvailabilityMacro=\(name): \(value)")
  }
)

let _settings: [SwiftSetting] = _baseSettings + extraSettings

struct CustomTarget {
  enum Kind { case exported, hidden, test }
  var kind: Kind
  var name: String
  var dependencies: [Target.Dependency]
  var settings: [SwiftSetting]

  static func target(kind: Kind, name: String, dependencies: [Target.Dependency] = [], settings: [SwiftSetting] = []) -> CustomTarget {
    CustomTarget(kind: kind, name: name, dependencies: dependencies, settings: settings)
  }

  func toTarget() -> Target {
    switch kind {
    case .test: return .testTarget(name: name, dependencies: dependencies, swiftSettings: settings)
    default: return .target(name: name, dependencies: dependencies, swiftSettings: settings)
    }
  }
}

let targets: [CustomTarget] = [
  .target(kind: .exported, name: "DequeModule", dependencies: ["InternalCollectionsUtilities"], settings: _settings),
  .target(kind: .hidden, name: "InternalCollectionsUtilities", settings: _settings),
  .target(kind: .exported, name: "Collections", dependencies: ["DequeModule"]),
]

let _products: [Product] = targets.compactMap { t in
  guard t.kind == .exported else { return nil }
  return .library(name: t.name, targets: [t.name])
}

let package = Package(
  name: "swift-collections",
  products: _products,
  traits: _traits,
  targets: targets.map { $0.toTarget() })
