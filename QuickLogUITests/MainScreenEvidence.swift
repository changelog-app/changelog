import XCTest

/// Only real scrolling shows a Stop nobody can reach, and only the real tabs and toolbar show what fits.
extension QuickLogScreenshotTests {
  private static let logButtons = ["logBottle", "logNursing", "logDiaper", "logPump"]

  @MainActor
  func testMainScreen() throws {
    try captureRunningFeed()
    try captureIdle()
    try captureRings()
    try captureSmallPhone()
    try captureLargestText()
  }

  @MainActor
  private func launchMainScreen(
    _ extra: String..., now: String = "2026-12-15T15:00"
  ) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", now, "-qaDayLineFixture", "YES",
        "-qaRadialClock", "YES",
        "-qaCustomizeSuite", "main-screen-\(UUID().uuidString)",
      ] + extra)
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: Self.busyTimeout))
    return app
  }

  @MainActor
  private func captureRunningFeed() throws {
    // The timer runs on the later of both clocks: a past date would show days of nursing.
    let app = try launchMainScreen(now: "2030-01-15T15:00")
    let list = app.timelineList
    let today = app.tabBars.buttons["Today"]
    try shoot(app, named: "main-top-nursing-light")
    app.tabBars.buttons["Trends"].tap()
    assertOneStop(in: app)
    try shoot(app, named: "main-trends-nursing-light")
    today.tap()
    XCTAssertTrue(
      app.buttons["logBottle"].wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
    drag(list, from: 0.7, to: 0.42)
    try shoot(app, named: "main-half-nursing-light")

    scrollFar(app)
    assertOneStop(in: app)
    for id in ["settings", "logAnything"] { XCTAssertTrue(app.buttons[id].isHittable, id) }
    try shoot(app, named: "main-far-nursing-light")
  }

  @MainActor
  private func captureIdle() throws {
    let app = try launchMainScreen()
    scrollFar(app)
    assertOneStop(in: app)
    stopFeed(in: app)
    scrollFar(app)
    try shoot(app, named: "main-far-light")

    app.tabBars.buttons["Today"].tap()
    for id in Self.logButtons {
      XCTAssertTrue(
        app.buttons[id].wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout), id)
    }
    try shoot(app, named: "main-top-light")
    drag(app.timelineList, from: 0.7, to: 0.42)
    try shoot(app, named: "main-half-light")
  }

  @MainActor
  private func captureRings() throws {
    let app = try launchMainScreen("-qaRadialPreview", "YES", "-qaRadialTimePreview", "YES")
    stopFeed(in: app)
    for (id, slot) in [("logPump", "Pump"), ("logNursing", "Nursing")] {
      let button = app.buttons[id]
      XCTAssertTrue(settled(button, enabled: true))
      let frame = button.frame
      let edge = frame.midX <= app.frame.midX ? frame.maxX - 24 : frame.minX + 24
      pressAndDragRadial(button, in: app, radius: 16, degrees: 0, touchX: edge)
      waitForLabel(element("qaRadialRing", in: app), slot, in: app)
      try shoot(app, named: "main-ring-\(slot.lowercased())-light")
    }
  }

  /// 375 by 667 points: everything a parent checks and taps, without scrolling.
  @MainActor
  private func captureSmallPhone() throws {
    let app = try launchMainScreen("-qaSmallPhone", "YES")
    stopFeed(in: app)
    let top = app.navigationBars.firstMatch.frame.maxY
    let bottom = app.tabBars.buttons["Today"].frame.minY
    for id in ["lastFeed", "lastDiaper", "nextFeedEstimate"] + Self.logButtons {
      let item = element(id, in: app)
      XCTAssertTrue(item.exists, id)
      XCTAssertGreaterThanOrEqual(item.frame.minY, top, id)
      XCTAssertLessThanOrEqual(item.frame.maxY, bottom, id)
    }
    try shoot(app, named: "main-small-light")
  }

  @MainActor
  private func captureLargestText() throws {
    let app = try launchMainScreen(
      "-qaInAppTimersOnly", Self.contentSizeArgument,
      UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue)
    assertPinned(app, "stopNursing", "switchSide")
    try shoot(app, named: "main-top-nursing-ax5-light")
    stopFeed(in: app)
    try shoot(app, named: "main-top-ax5-light")
  }

  @MainActor
  private func stopFeed(in app: XCUIApplication) {
    let stop = app.buttons["stopNursing"].firstMatch
    tapWhenEnabled(stop)
    XCTAssertTrue(stop.waitForNonExistence(timeout: Self.busyTimeout))
    assertSaved("Feed saved", in: app)
    waitForBannerToClear(app)
  }

  @MainActor
  private func scrollFar(_ app: XCUIApplication) {
    let bottle = app.buttons["logBottle"]
    for _ in 0..<6 where bottle.exists && bottle.isHittable {
      drag(app.timelineList, from: 0.75, to: 0.2)
    }
    drag(app.timelineList, from: 0.75, to: 0.45)
    XCTAssertFalse(
      Self.logButtons.contains { app.buttons[$0].exists && app.buttons[$0].isHittable })
  }

  @MainActor
  private func assertOneStop(in app: XCUIApplication) {
    let stop = app.buttons.matching(identifier: "stopNursing")
    XCTAssertTrue(stop.firstMatch.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
    XCTAssertEqual(stop.allElementsBoundByIndex.filter(\.isHittable).count, 1)
  }
}
