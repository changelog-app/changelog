import XCTest

/// Pictures of the last six hours on the first screen (`docs/design/first-screen-addendum.md`).
extension QuickLogScreenshotTests {
  @MainActor
  func testRecentLine() throws {
    // The timer runs on the later of both clocks: a past date would show days of nursing.
    let nursing = try launchRecentLine(now: "2030-01-15T15:00")
    let line = element("recentLine", in: nursing)
    XCTAssertTrue(line.waitForExistence(timeout: Self.busyTimeout))
    try shoot(nursing, named: "recent-line-nursing-light")

    let app = try launchRecentLine()
    finishRecentFeed(in: app)
    XCTAssertTrue(element("recentLine", in: app).waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "recent-line-rest-light")
    drag(app.timelineList, from: 0.75, to: 0.25)
    let day = element("timelineDay", in: app)
    XCTAssertTrue(day.exists)
    XCTAssertGreaterThan(day.frame.minY, app.navigationBars.firstMatch.frame.maxY)
    XCTAssertFalse(element("timelineDayLine", in: app).exists)
    try shoot(app, named: "recent-line-days-light")

    let five = #"{"order":["bottle","diaper","nursing","pump","growth"],"hidden":[]}"#
    let stored = Data(five.utf8).map { String(format: "%02x", $0) }.joined()
    let buttons = ["-quickLogButtons", "<\(stored)>"]
    let fiveNursing = try launchRecentLine(buttons, now: "2030-01-15T15:00")
    XCTAssertTrue(
      element("recentLine", in: fiveNursing).waitForExistence(timeout: Self.busyTimeout))
    try shoot(fiveNursing, named: "recent-line-five-nursing-light")
    let fiveRest = try launchRecentLine(buttons)
    finishRecentFeed(in: fiveRest)
    XCTAssertFalse(element("recentLine", in: fiveRest).exists)
    try shoot(fiveRest, named: "recent-line-five-light")

    let small = ["-qaSmallPhone", "YES", "-quickLogButtons", "<7b7d>"]
    let smallNursing = try launchRecentLine(small, now: "2030-01-15T15:00")
    XCTAssertFalse(element("recentLine", in: smallNursing).exists)
    try shoot(smallNursing, named: "recent-line-small-nursing-light")
    let smallRest = try launchRecentLine(small)
    finishRecentFeed(in: smallRest)
    XCTAssertFalse(element("recentLine", in: smallRest).exists)
    try shoot(smallRest, named: "recent-line-small-light")
    smallRest.terminate()
    captureRecentLineBoard()
  }

  @MainActor
  private func launchRecentLine(
    _ extra: [String] = [], now: String = "2026-12-15T15:00"
  ) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", now, "-qaDayLineFixture", "YES",
        "-qaRadialClock", "YES", "-qaInAppTimersOnly",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ] + extra)
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: Self.busyTimeout))
    return app
  }

  @MainActor
  private func finishRecentFeed(in app: XCUIApplication) {
    let stop = app.buttons["stopNursing"].firstMatch
    tapWhenEnabled(stop)
    XCTAssertTrue(stop.waitForNonExistence(timeout: Self.busyTimeout))
    waitForBannerToClear(app)
  }

  @MainActor
  private func captureRecentLineBoard() {
    let app = XCUIApplication()
    for mode in ["light", "dark"] {
      app.terminate()
      app.launchArguments =
        ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        + widgetFaceArguments("idle", mode: mode) + ["-qaRecentLineBoard", "YES"]
      app.launch()
      let board = element("recent-line-board", in: app)
      XCTAssertTrue(board.waitForExistence(timeout: Self.busyTimeout))
      let attachment = XCTAttachment(screenshot: board.screenshot())
      attachment.name = "recent-line-cases-\(mode)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }
}
