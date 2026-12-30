import XCTest

/// One place for each screen: how a test opens it, reaches a control in it and reads it. Controls go by identifier, so
/// a button that moves or a text that changes breaks no walk.
extension QuickLogScreenshotTests {
  static let english = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]

  /// Scrolls down until the control can be tapped. Half the page at a time: nothing is skipped.
  @MainActor
  func reach(
    _ control: XCUIElement, in scroll: XCUIElement,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(scroll.waitForExistence(timeout: Self.busyTimeout), file: file, line: line)
    for _ in 0..<14 where !(control.exists && control.isHittable) {
      drag(scroll, from: 0.8, to: 0.3)
    }
    XCTAssertTrue(
      control.exists && control.isHittable, "Nobody can reach \(control)", file: file, line: line)
  }

  // MARK: Settings and the pages it opens

  @MainActor
  func openSettings(_ id: String? = nil, in app: XCUIApplication) {
    let scroll = app.scrollViews["settingsScroll"]
    if !scroll.exists { tapWhenEnabled(app.buttons["settings"]) }
    XCTAssertTrue(scroll.waitForExistence(timeout: Self.busyTimeout), "Settings did not open")
    guard let id else { return }
    reach(app.buttons[id], in: scroll)
    tapWhenEnabled(app.buttons[id])
  }

  @MainActor
  func closeSettings(in app: XCUIApplication) {
    tapWhenEnabled(app.buttons["settingsDone"])
    XCTAssertTrue(
      app.scrollViews["settingsScroll"].waitForNonExistence(timeout: Self.busyTimeout))
  }

  /// Back from the page with this title.
  @MainActor
  func goBack(from title: String, in app: XCUIApplication) {
    tapWhenEnabled(app.navigationBars[title].buttons.firstMatch)
  }

  /// Caregivers on a synthetic server (`App/CaregiverQA.swift`). Role: owner or join.
  @MainActor
  func openCaregivers(
    role: String, extra: [String] = [], journal: UUID = UUID()
  ) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", journal.uuidString, "-qaCaregivers", role, "--fake-account-signed-in",
      ] + Self.english + extra)
    openSettings("settingsCaregivers", in: app)
    return app
  }

  @MainActor
  func waitForSync(_ value: String, in app: XCUIApplication) {
    let toggle = app.switches["settingsSyncSwitch"]
    XCTAssertTrue(toggle.waitForValue(value), "Sync is not \(value == "1" ? "on" : "off")")
  }

  // MARK: Today

  @MainActor
  func timelineRow(_ text: String, in app: XCUIApplication) -> XCUIElement {
    timelineRows(text, in: app).firstMatch
  }

  @MainActor
  func timelineRows(_ text: String, in app: XCUIApplication) -> XCUIElementQuery {
    app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label CONTAINS[c] %@", text))
  }

  /// Exactly one entry with this text, wherever it is in the list.
  @MainActor
  func assertOneRow(_ text: String, in app: XCUIApplication) {
    revealRow(timelineRow(text, in: app), in: app)
    XCTAssertEqual(timelineRows(text, in: app).count, 1, text)
  }

  @MainActor
  func assertEmptyLog(in app: XCUIApplication) {
    XCTAssertTrue(
      app.staticTexts[XCUIApplication.emptyLog].waitForExistence(timeout: Self.busyTimeout),
      "Entries are still on this iPhone")
    XCTAssertFalse(element("timelineRow", in: app).exists)
    XCTAssertFalse(element("lastDiaper", in: app).exists)
  }

  @MainActor
  func stopNursing(in app: XCUIApplication) {
    let stop = app.buttons["stopNursing"].firstMatch
    tapWhenEnabled(stop)
    XCTAssertTrue(stop.waitForNonExistence(timeout: Self.busyTimeout), "Stop did not stop")
  }

  /// Rows leave the List's tree off screen: go up first, then down to the row.
  @MainActor
  func revealRow(_ row: XCUIElement, in app: XCUIApplication) {
    func shown() -> Bool {
      guard row.exists, row.isHittable else { return false }
      let dock = app.buttons["stopNursing"]
      let docked = dock.exists && dock.frame.minY > row.frame.midY
      let bottom = min(app.tabBars.firstMatch.frame.minY, docked ? dock.frame.minY : .infinity)
      return row.frame.minY >= app.navigationBars.firstMatch.frame.maxY
        && row.frame.maxY <= bottom - 8
    }
    let upward = Array(repeating: (from: CGFloat(0.3), to: CGFloat(0.7)), count: 3)
    let downward = Array(repeating: (from: CGFloat(0.6), to: CGFloat(0.4)), count: 14)
    for step in upward + downward {
      if shown() { break }
      drag(app.timelineList, from: step.from, to: step.to)
    }
    XCTAssertTrue(shown() && settled(row), "Row not reachable: \(row)")
  }
}
