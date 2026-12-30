import XCTest

/// Only real scrolling and the real tab bar show it: a feed runs and nobody can stop it, the log buttons, Settings or +
/// are covered, or Trends shows nothing of what was logged.
extension QuickLogScreenshotTests {
  private static let logButtons = ["logBottle", "logNursing", "logDiaper", "logPump"]

  @MainActor
  func testMainScreen() throws {
    // The timer runs on the later of both clocks: a past date would show days of nursing.
    let running = try launchMainScreen(now: "2030-01-15T15:00")
    try shoot(running, named: "main-top-nursing-light")
    running.tabBars.buttons["Trends"].tap()
    assertOneStop(in: running)
    try shoot(running, named: "main-trends-nursing-light")
    tapWhenEnabled(running.buttons["trendsTab.pumping"])
    XCTAssertTrue(
      running.buttons.matching(identifier: "trendsRow")
        .matching(NSPredicate(format: "label BEGINSWITH 'Pump'")).firstMatch
        .waitForExistence(timeout: Self.busyTimeout), "Trends hides the logged pumps")
    running.terminate()

    // The journal takes no Stop from the future.
    let app = try launchMainScreen(now: "2026-12-15T15:00")
    let bottle = app.buttons["logBottle"]
    XCTAssertTrue(bottle.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
    for _ in 0..<6 where bottle.exists && bottle.isHittable {
      drag(app.timelineList, from: 0.75, to: 0.2)
    }
    drag(app.timelineList, from: 0.75, to: 0.45)
    assertOneStop(in: app)
    for id in ["settings", "logAnything"] { XCTAssertTrue(app.buttons[id].isHittable, id) }
    try shoot(app, named: "main-far-nursing-light")
    stopNursing(in: app)

    app.showTop()
    for id in Self.logButtons {
      XCTAssertTrue(
        app.buttons[id].wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout), id)
    }
    waitForBannerToClear(app)
    try shoot(app, named: "main-top-light")
  }

  @MainActor
  private func launchMainScreen(now: String) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", now, "-qaDayLineFixture", "YES",
        "-qaRadialClock", "YES", "-qaCustomizeSuite", "main-screen-\(UUID().uuidString)",
      ] + Self.english)
    assertOneStop(in: app)
    return app
  }

  @MainActor
  private func assertOneStop(in app: XCUIApplication) {
    let stop = app.buttons.matching(identifier: "stopNursing")
    XCTAssertTrue(stop.firstMatch.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(stop.firstMatch.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
    XCTAssertEqual(stop.allElementsBoundByIndex.filter(\.isHittable).count, 1)
  }
}
