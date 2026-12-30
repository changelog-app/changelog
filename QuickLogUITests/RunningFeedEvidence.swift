import XCTest

/// Only a real app that leaves and returns shows it: the running timer stands still, or lost the time it was away.
extension QuickLogScreenshotTests {
  @MainActor
  func testRunningFeedTimer() throws {
    // The timer runs on the later of both clocks: a future date freezes it at 31 minutes.
    let arguments =
      ["-qaDayLineFixture", "YES", "-qaInAppTimersOnly"] + Self.english
    let frozen = try launchOnFreshSimulator(
      arguments: ["-qaJournal", UUID().uuidString, "-qaNow", "2030-01-15T15:00"] + arguments)
    let feed = element("runningFeed", in: frozen)
    XCTAssertTrue(feed.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(feed.label, "Nursing, left side")
    XCTAssertTrue(feed.waitForValue("31 minutes elapsed. Started 2:29"), "\(feed.value ?? "")")
    try shoot(frozen, named: "running-feed-light")
    relaunchAtAX5(frozen)
    XCTAssertTrue(feed.waitForExistence(timeout: Self.busyTimeout))
    for _ in 0..<6 where !(feed.exists && feed.frame.maxY < dockTop(frozen)) {
      drag(frozen.timelineList, from: 0.6, to: 0.4)
    }
    try shoot(frozen, named: "running-feed-ax5-light")
    frozen.terminate()

    let app = try launchOnFreshSimulator(
      arguments: ["-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T15:00"] + arguments)
    let live = element("runningFeed", in: app)
    XCTAssertTrue(live.waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "running-feed-hours-light")
    try assertCounts(live)
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(
      app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    pause(5)
    app.activate()
    XCTAssertTrue(live.waitForExistence(timeout: Self.busyTimeout))
    try assertCounts(live)
    tapWhenEnabled(live)
    XCTAssertTrue(app.navigationBars["Edit feed"].waitForExistence(timeout: Self.busyTimeout))
  }

  /// The spoken time is as far from the stored start as this Mac's clock, before and after a few seconds.
  @MainActor
  private func assertCounts(_ feed: XCUIElement) throws {
    let start = try XCTUnwrap(
      Calendar.current.date(
        from: DateComponents(year: 2026, month: 12, day: 15, hour: 14, minute: 29)))
    for _ in 0..<2 {
      let asked = Date.now
      let value = try XCTUnwrap(feed.value as? String)
      let shown = try seconds(value)
      XCTAssertGreaterThanOrEqual(shown, asked.timeIntervalSince(start) - 2, value)
      XCTAssertLessThanOrEqual(shown, Date.now.timeIntervalSince(start), value)
      pause(3)
    }
  }

  private func seconds(_ value: String) throws -> TimeInterval {
    let units = ["hour": 3600.0, "minute": 60, "second": 1]
    let parts = value.matches(of: /([\d,]+) (hour|minute|second)/)
    XCTAssertFalse(parts.isEmpty, value)
    return try parts.reduce(0) { sum, part in
      let number = try XCTUnwrap(Double(part.1.filter { $0 != "," }))
      return sum + number * (units[String(part.2)] ?? 0)
    }
  }
}
