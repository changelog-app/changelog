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

extension WidgetScreenshotTests {
  @MainActor
  func checkRowsAbsent(_ rows: [String], on springboard: XCUIApplication) throws {
    let widget = try XCTUnwrap(
      springboard.icons.matching(
        NSPredicate(format: "identifier == %@ AND value == %@", "Changelog", "Widget")
      ).allElementsBoundByIndex.first(where: \.isHittable), "No visible Changelog widget")
    for row in rows {
      let named = NSPredicate(format: "label CONTAINS[c] %@", row)
      XCTAssertFalse(widget.descendants(matching: .any).matching(named).firstMatch.exists, row)
      // The real feed's Live Activity outlives the switch (sync-design §10). Outside the widget,
      // only the Dynamic Island above it may show that feed, by kind alone.
      for other in springboard.descendants(matching: .any).matching(named).allElementsBoundByIndex
      where !widget.frame.contains(other.frame) {
        let label = other.label.trimmingCharacters(in: .whitespaces)
        XCTAssertTrue(
          row == "Nursing" && label == "Nursing" && !other.frame.isEmpty
            && other.frame.maxY <= widget.frame.minY,
          "\(row) outside the widget: '\(label)' at \(other.frame)")
      }
    }
  }
}
