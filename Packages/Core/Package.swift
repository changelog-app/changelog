// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Core",
  platforms: [.iOS("27.0"), .macOS(.v13)],
  products: [.library(name: "Core", targets: ["Core"])],
  targets: [
    .target(name: "Core", swiftSettings: [.treatAllWarnings(as: .error)]),
    .testTarget(
      name: "CoreTests", dependencies: ["Core"], swiftSettings: [.treatAllWarnings(as: .error)]),
  ]
)
