import XCTest

/// Apple's tab bar with + as its prominent tab (`docs/design/bottom-bar-addendum.md`), on the real bar.
/// Only it shows: nobody can reach + or a tab, one of them moves with the page, or + opens a page of its own.
extension QuickLogScreenshotTests {
  @MainActor
  func testSystemBar() throws {
    let board = PanelBoard()
    let app = try launchSystemBar(now: "2026-12-15T15:00")
    stopNursing(in: app)
    waitForBannerToClear(app)
    let places = barPlaces("logAnything", in: app)
    try board.add(app, in: self, "rest")
    let top = app.buttons["logBottle"]
    let start = top.frame.minY
    drag(app.timelineList, from: 0.75, to: 0.25)
    let scrolled = top.frame.minY
    XCTAssertLessThan(scrolled, start - 100, "The page didn't scroll")
    try board.add(app, in: self, "scrolled")
    openAndCancel("logAnything", title: "Log", in: app)
    XCTAssertEqual(top.frame.minY, scrolled, accuracy: 1, "+ scrolled the page")
    tapWhenEnabled(app.buttons["todayTab"])
    let isBack = top.wait(for: \.frame.minY, toEqual: start, timeout: Self.busyTimeout)
    XCTAssertTrue(isBack, "Today isn't at its top")

    tapWhenEnabled(app.buttons["trendsTab"])
    XCTAssertTrue(app.buttons["addMeasurement"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(barPlaces("addMeasurement", in: app), places)
    openAndCancel("addMeasurement", title: "Growth", in: app)
    XCTAssertTrue(app.buttons["trendsTab"].isSelected)
    try board.add(app, in: self, "Trends")

    openSettings(in: app)
    XCTAssertTrue(app.buttons["logAnything"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(barPlaces("logAnything", in: app), places)
    try board.add(app, in: self, "Settings")
    tapWhenEnabled(app.buttons["logAnything"])
    XCTAssertTrue(app.buttons["logPicker.note"].waitForExistence(timeout: Self.busyTimeout))
    try board.add(app, in: self, "Log on Settings")
    tapWhenEnabled(app.navigationBars["Log"].buttons["Cancel"])
    openSettings("settingsLogButtons", in: app)
    let page = app.navigationBars["Log buttons"]
    XCTAssertTrue(page.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(barPlaces("logAnything", in: app), places)
    openAndCancel("logAnything", title: "Log", in: app)
    XCTAssertTrue(page.exists, "Log left the page behind Settings")
    try board.add(app, in: self, "behind Settings")
    tapWhenEnabled(app.buttons["todayTab"])
    XCTAssertTrue(page.waitForNonExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.buttons["settings"])
    XCTAssertTrue(page.waitForExistence(timeout: Self.busyTimeout), "Settings lost its page")

    let above = PanelBoard()
    try captureNursingAndSmall(on: board, above: above, places: places)
    _ = try captureOfflineFeed(on: above)
    try board.attach(to: self, named: "system-bar-light")
    try above.attach(to: self, named: "system-bar-above-light")
  }

  @MainActor
  private func captureNursingAndSmall(
    on board: PanelBoard, above: PanelBoard, places: [CGRect]
  ) throws {
    let nursing = try launchSystemBar(
      ["-qaFailSaves", "YES", "-qaTestDynamicType", "YES"], now: "2030-01-15T15:00")
    XCTAssertEqual(barPlaces("logAnything", in: nursing), places)
    try board.add(nursing, in: self, "nursing")
    drag(nursing.timelineList, from: 0.7, to: 0.2)
    XCTAssertTrue(nursing.buttons["stopNursing"].isHittable)
    try board.add(nursing, in: self, "nursing, scrolled")
    try captureFailedStop(in: nursing, on: above)

    let buttons = #"{"order":["bottle","diaper","nursing","pump","growth"],"hidden":[]}"#
    let stored = Data(buttons.utf8).map { String(format: "%02x", $0) }.joined()
    let small = try launchSystemBar(
      ["-qaSmallPhone", "YES", "-quickLogButtons", "<\(stored)>"], now: "2026-12-15T15:00")
    stopNursing(in: small)
    waitForBannerToClear(small)
    XCTAssertTrue(small.buttons["logGrowth"].isHittable)
    try board.add(small, in: self, "small, five buttons")
  }

  @MainActor
  private func barPlaces(_ add: String, in app: XCUIApplication) -> [CGRect] {
    ["todayTab", "trendsTab", "settings", add].map { app.buttons[$0].frame }
  }

  @MainActor
  private func openAndCancel(
    _ add: String, title: String, in app: XCUIApplication, line: UInt = #line
  ) {
    tapWhenEnabled(app.buttons[add])
    let drawer = app.navigationBars[title]
    XCTAssertTrue(
      drawer.waitForExistence(timeout: Self.busyTimeout), "+ opened nothing", line: line)
    tapWhenEnabled(drawer.buttons["Cancel"])
    XCTAssertTrue(drawer.waitForNonExistence(timeout: Self.busyTimeout), line: line)
  }

  /// A feed runs at the start.
  @MainActor
  private func launchSystemBar(_ extra: [String] = [], now: String) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", now, "-qaDayLineFixture", "YES",
        "-qaInAppTimersOnly",
      ] + Self.english + extra)
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: Self.busyTimeout))
    return app
  }
}
