import XCTest

extension QuickLogScreenshotTests {
  /// The board sets its own mode, so each picture needs a launch.
  @MainActor
  func testLiveActivity() throws {
    for board in ["lock", "island-ax"] {
      let app = try launchOnFreshSimulator(
        arguments: [
          "-qaJournal", UUID().uuidString, "-qaLiveActivity", board, "-AppleLanguages", "(en)",
          "-AppleLocale", "en_US", "-qaWidgetAppearance", "light",
        ])
      let flag = try XCTUnwrap(app.launchArguments.firstIndex(of: "-qaWidgetAppearance"))
      try shoot(
        app, named: "live-activity-\(board)-light",
        enter: { mode in
          if app.launchArguments[flag + 1] != "\(mode)" {
            app.terminate()
            app.launchArguments[flag + 1] = "\(mode)"
            app.launch()
          }
          checkLiveActivity(board, in: app)
        })
      app.terminate()
    }
  }

  @MainActor
  private func checkLiveActivity(_ board: String, in app: XCUIApplication) {
    XCTAssertTrue(app.buttons["Stop pumping"].firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Stop nursing"].firstMatch.exists)
    XCTAssertTrue(app.buttons["Switch side"].firstMatch.exists)
    guard board == "island-ax" else { return }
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
}
