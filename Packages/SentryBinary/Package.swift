// swift-tools-version: 6.2
import PackageDescription

// Sentry's own package lists seven binaries, and SwiftPM downloads all of them (918 MB) for the one we use.
// This is their "Sentry-WithoutUIKitOrAppKit", pinned by version and checksum: ADR 0029 says why this one.
let release = "https://github.com/getsentry/sentry-cocoa/releases/download/9.38.0"

let package = Package(
  name: "SentryBinary",
  platforms: [.iOS("27.0"), .macOS(.v14)],
  products: [.library(name: "SentryBinary", targets: ["SentryWithoutUIKit"])],
  targets: [
    .binaryTarget(
      name: "SentryWithoutUIKit", url: "\(release)/Sentry-WithoutUIKitOrAppKit.xcframework.zip",
      checksum: "8db67c5e80d4456a0c0be6bce164283be098ebd320e0fffdfc4642ae90d132b7")
  ]
)
