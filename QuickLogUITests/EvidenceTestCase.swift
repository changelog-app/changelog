import XCTest

/// Failure evidence (coordinator 2026-12-23): Copilot cannot run iOS, and 6 of 21 named red rounds failed the same test
/// again after a blind fix. On a failure, append the labels on screen to the issue text (its log line becomes the CI
/// annotation the repair note quotes) and attach the screenshot and UI tree (`ci-ios-failure` artifact).
class EvidenceTestCase: XCTestCase {
  private var collecting = false

  override func record(_ issue: XCTIssue) {
    guard !collecting, Thread.isMainThread else { return super.record(issue) }
    collecting = true
    defer { collecting = false }
    // A silent accessibility server stalls the tree query too (#502 run 50679164223): screenshot only.
    let stalled = Self.stalls.contains { issue.compactDescription.contains($0) }
    let (png, tree) = MainActor.assumeIsolated { () -> (Data, String?) in
      (
        XCUIScreen.main.screenshot().pngRepresentation,
        stalled ? nil : Self.foreground().debugDescription
      )
    }
    var issue = issue
    let screen = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
    screen.name = "failure-screen"
    issue.add(screen)
    if let tree {
      let text = XCTAttachment(string: tree)
      text.name = "failure-ui-tree"
      issue.add(text)
      issue.compactDescription += Self.visible(tree)
    }
    super.record(issue)
  }

  static let stalls = [
    "Timed out while evaluating UI query", "Failed to get matching snapshot", "Lost connection",
  ]

  @MainActor
  static func foreground() -> XCUIApplication {
    let app = XCUIApplication()
    return app.state == .runningForeground
      ? app : XCUIApplication(bundleIdentifier: "com.apple.springboard")
  }

  /// " Visible: A · B · …": the first 25 distinct labels of the UI tree, 40 characters each.
  static func visible(_ tree: String) -> String {
    var labels: [String] = []
    for line in tree.split(separator: "\n") {
      guard let match = line.firstMatch(of: /label: '(.*?)'(?:,|$)/) else { continue }
      let label = String(match.1.trimmingCharacters(in: .whitespaces).prefix(40))
      if !label.isEmpty, !labels.contains(label) { labels.append(label) }
      if labels.count == 25 { break }
    }
    return labels.isEmpty
      ? " Visible: no labeled element." : " Visible: " + labels.joined(separator: " · ")
  }
}
