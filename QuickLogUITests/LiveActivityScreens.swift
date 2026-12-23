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
      XCTAssertTrue(app.buttons["Switch side"].firstMatch.exists)
      if board == "island-ax" {
        XCTAssertEqual(element("feedTimerSwitched", in: app).label, "Switched")
        XCTAssertFalse(app.buttons["Switched"].firstMatch.exists)
        for label in ["Stop nursing", "Stop pumping", "Switch side"] {
          let controls = app.buttons.matching(NSPredicate(format: "label == %@", label))
          XCTAssertEqual(controls.count, label == "Stop nursing" ? 3 : 2)
          for button in controls.allElementsBoundByIndex {
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            XCTAssertTrue(app.frame.contains(button.frame))
          }
        }
      }
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "live-activity-\(board)-\(palette.rawValue)"
      shot.lifetime = .keepAlways
      add(shot)
      app.terminate()
    }
  }
}
