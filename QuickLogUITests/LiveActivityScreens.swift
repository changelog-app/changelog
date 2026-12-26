import XCTest

extension QuickLogScreenshotTests {
  /// The board sets its own mode, so each picture needs a launch.
  @MainActor
  func testLiveActivity() throws {
    for (board, mode) in [
      ("lock", "light"), ("lock", "dark"), ("island-ax", "light"), ("island-ax", "dark"),
    ] {
      let app = try launchOnFreshSimulator(
        arguments: [
          "-qaJournal", UUID().uuidString, "-qaWidgetAppearance", mode,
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
      shot.name = "live-activity-\(board)-\(mode)"
      shot.lifetime = .keepAlways
      add(shot)
      app.terminate()
    }
  }
}
