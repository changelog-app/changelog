import XCTest
import notify

/// Pictures of the last six hours on the first screen (`docs/design/first-screen-addendum.md`).
extension QuickLogScreenshotTests {
  @MainActor
  func testRecentLine() throws {
    // The timer runs on the later of both clocks: a past date would show days of nursing.
    let nursing = try launchRecentLine(now: "2030-01-15T15:00")
    let line = element("recentLine", in: nursing)
    XCTAssertTrue(line.waitForExistence(timeout: Self.busyTimeout))
    try shoot(nursing, named: "recent-line-nursing-light")

    let app = try launchRecentLine(["-qaTestDynamicType", "YES"])
    finishRecentFeed(in: app)
    XCTAssertTrue(element("recentLine", in: app).waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "recent-line-rest-light")
    drag(app.timelineList, from: 0.75, to: 0.25)
    let day = element("timelineDay", in: app)
    XCTAssertTrue(day.exists)
    XCTAssertGreaterThan(day.frame.minY, app.pageTop)
    XCTAssertFalse(element("timelineDayLine", in: app).exists)
    try shoot(app, named: "recent-line-days-light")
    try checkRecentLineAtLargeText(in: app)

    let five = #"{"order":["bottle","diaper","nursing","pump","growth"],"hidden":[]}"#
    let stored = Data(five.utf8).map { String(format: "%02x", $0) }.joined()
    let buttons = ["-quickLogButtons", "<\(stored)>"]
    let fiveNursing = try launchRecentLine(buttons, now: "2030-01-15T15:00")
    XCTAssertTrue(
      element("recentLine", in: fiveNursing).waitForExistence(timeout: Self.busyTimeout))
    try shoot(fiveNursing, named: "recent-line-five-nursing-light")
    let fiveRest = try launchRecentLine(buttons)
    finishRecentFeed(in: fiveRest)
    XCTAssertTrue(
      element("recentLine", in: fiveRest).waitForExistence(timeout: Self.busyTimeout),
      "Start and Stop may not change whether the line shows")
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

  /// The text size changes while the six hours show: the newest day takes its line back, and gives it up again.
  @MainActor
  private func checkRecentLineAtLargeText(in app: XCUIApplication) throws {
    notify_post("com.kivarsha.changelog.qa-text-size.accessibility1")
    tapWhenEnabled(app.buttons["todayTab"])
    let dayLine = app.descendants(matching: .any).matching(identifier: "timelineDayLine")
      .matching(NSPredicate(format: "label CONTAINS 'December 15'")).firstMatch
    let bottom = app.bottomBar.frame.minY
    for _ in 0..<10 where !(dayLine.exists && dayLine.frame.maxY < bottom) {
      drag(app.timelineList, from: 0.7, to: 0.5)
    }
    XCTAssertTrue(dayLine.exists, "The newest day has no line at large text")
    XCTAssertGreaterThan(dayLine.frame.minY, app.pageTop)
    XCTAssertFalse(element("recentLine", in: app).exists)
    try shoot(app, named: "recent-line-large-text-light")

    notify_post("com.kivarsha.changelog.qa-text-size.large")
    tapWhenEnabled(app.buttons["todayTab"])
    XCTAssertTrue(element("recentLine", in: app).waitForExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(dayLine.exists)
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
