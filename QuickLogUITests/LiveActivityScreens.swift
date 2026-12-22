import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testLiveActivityLight() throws {
    try captureLiveActivity(.light)
  }

  @MainActor
  func testLiveActivityDark() throws {
    try captureLiveActivity(.dark)
  }

  @MainActor
  private func captureLiveActivity(_ palette: Palette) throws {
    for board in ["lock", "island-ax"] {
      let app = try launchOnFreshSimulator(
        palette,
        arguments: [
          "-qaJournal", UUID().uuidString, "-qaWidgetAppearance", palette.rawValue,
          "-qaLiveActivity", board, "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        ])
      XCTAssertTrue(app.buttons["Stop pumping"].firstMatch.waitForExistence(timeout: 10))
      XCTAssertTrue(app.buttons["Stop nursing"].firstMatch.exists)
      XCTAssertTrue(app.buttons[board == "lock" ? "Switch side" : "Switched"].firstMatch.exists)
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "live-activity-\(board)-\(palette.rawValue)"
      shot.lifetime = .keepAlways
      add(shot)
      app.terminate()
    }
  }
}
