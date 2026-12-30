import XCTest

/// Pictures of the first screen (#880): log buttons above the tab bar, free space where there is room.
extension QuickLogScreenshotTests {
  @MainActor
  func testFirstScreen() throws {
    try captureFirstScreen()
    try captureFirstScreenFiveButtons()
    try captureFirstScreenNotice()
    try captureFirstScreenSmallPhone()
    try captureFirstScreenLargestText()
  }

  @MainActor
  private func launchFirstScreen(
    _ extra: [String], now: String = "2026-12-15T15:00"
  ) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", now, "-qaRadialClock", "YES",
        "-qaInAppTimersOnly",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ] + extra)
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: Self.busyTimeout))
    return app
  }

  @MainActor
  private func captureFirstScreen() throws {
    // The timer runs on the later of both clocks: a past date would show days of nursing.
    let nursing = try launchFirstScreen(["-qaDayLineFixture", "YES"], now: "2030-01-15T15:00")
    assertButtonsAtBottom(nursing, lowest: "stopNursing")
    try shoot(nursing, named: "first-screen-nursing-light")

    let app = try launchFirstScreen(["-qaDayLineFixture", "YES"])
    finishFeed(in: app)
    assertButtonsAtBottom(app, lowest: "logPump")
    let pump = app.buttons["logPump"].frame
    try shoot(app, named: "first-screen-idle-light")

    logDiaper("Wet", in: app)
    XCTAssertTrue(settled(app.buttons["logPump"], enabled: true))
    XCTAssertLessThan(app.buttons["logPump"].frame.maxY, pump.maxY - 40, "Below the message")
    try shoot(app, named: "first-screen-message-light")
    waitForBannerToClear(app)

    drag(app.timelineList, from: 0.75, to: 0.25)
    try shoot(app, named: "first-screen-scrolled-light")
    app.showTop()
    XCTAssertTrue(settled(app.buttons["logPump"], enabled: true))
    XCTAssertEqual(app.buttons["logPump"].frame.maxY, pump.maxY, accuracy: 1)
  }

  @MainActor
  private func captureFirstScreenFiveButtons() throws {
    let buttons = #"{"order":["bottle","diaper","nursing","pump","growth"],"hidden":[]}"#
    let stored = Data(buttons.utf8).map { String(format: "%02x", $0) }.joined()
    let app = try launchFirstScreen(["-qaDayLineFixture", "YES", "-quickLogButtons", "<\(stored)>"])
    finishFeed(in: app)
    assertButtonsAtBottom(app, lowest: "logGrowth")
    try shoot(app, named: "first-screen-five-light")
  }

  @MainActor
  private func captureFirstScreenNotice() throws {
    let app = try launchFirstScreen(["-qaNewerFixture", "mixed"])
    XCTAssertTrue(
      element("newerEntriesNotice", in: app).waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "first-screen-notice-light")
  }

  @MainActor
  private func captureFirstScreenSmallPhone() throws {
    let small = ["-qaDayLineFixture", "YES", "-qaSmallPhone", "YES"]
    let nursing = try launchFirstScreen(small, now: "2030-01-15T15:00")
    XCTAssertTrue(nursing.buttons["stopNursing"].firstMatch.isHittable)
    try shoot(nursing, named: "first-screen-small-nursing-light")
    let app = try launchFirstScreen(small)
    finishFeed(in: app)
    try shoot(app, named: "first-screen-small-light")
  }

  @MainActor
  private func captureFirstScreenLargestText() throws {
    let app = try launchFirstScreen([
      "-qaDayLineFixture", "YES", Self.contentSizeArgument,
      UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
    ])
    finishFeed(in: app)
    try shoot(app, named: "first-screen-ax5-light")
  }

  @MainActor
  private func finishFeed(in app: XCUIApplication) {
    let stop = app.buttons["stopNursing"].firstMatch
    tapWhenEnabled(stop)
    XCTAssertTrue(stop.waitForNonExistence(timeout: Self.busyTimeout))
    waitForBannerToClear(app)
  }

  @MainActor
  private func assertButtonsAtBottom(_ app: XCUIApplication, lowest id: String) {
    let button = app.buttons[id].firstMatch
    XCTAssertTrue(settled(button, enabled: true))
    let gap = app.tabBars.firstMatch.frame.minY - button.frame.maxY
    XCTAssertGreaterThanOrEqual(gap, 8, id)
    XCTAssertLessThanOrEqual(gap, 40, id)
  }
}
