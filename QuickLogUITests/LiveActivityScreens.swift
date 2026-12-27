import XCTest

extension QuickLogScreenshotTests {
  /// The board sets its own mode, so each picture needs a launch.
  @MainActor
  func testLiveActivity() throws {
    for board in ["lock", "island-ax", "sides-lock", "sides-ax", "sides-island"] {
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
    if board.hasPrefix("sides") { return checkSides(board, in: app) }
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

  /// Every face speaks its side, then the time: cards, then the compact time and the minimal glyph.
  @MainActor
  private func checkSides(_ board: String, in app: XCUIApplication) {
    XCTAssertTrue(app.buttons["Stop nursing"].firstMatch.waitForExistence(timeout: 10))
    let copies = board == "sides-island" ? 3 : 1
    var expected = [
      "Nursing, left side": copies, "Nursing, right side": copies, "Nursing": copies,
      "Nursing, both sides": board == "sides-lock" ? 1 : 0,
    ]
    if board == "sides-ax" { expected["Nursing, right side"] = 2 }
    for (label, count) in expected {
      let faces = app.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@ AND value CONTAINS 'minute'", label))
      XCTAssertEqual(faces.count, count, label)
    }
  }
}
