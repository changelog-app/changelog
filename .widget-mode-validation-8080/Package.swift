// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "Validation", dependencies: [.package(path: "../Packages/Core")], targets: [
 .target(name: "WidgetKit", path: "WidgetKit"),
 .testTarget(name: "ModeTests", dependencies: ["WidgetKit", .product(name: "Core", package: "Core")], path: "Tests")])
