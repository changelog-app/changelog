import XCTest

/// Pictures of Today before and after its first scroll: no days and no scroll bar at rest.
extension QuickLogScreenshotTests {
  @MainActor
  func testFirstScroll() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T15:00", "-qaLongLogFixture", "YES",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ])
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(settled(app.buttons["logPump"], enabled: true))
    let line = element("timelineDayLine", in: app)
    let bar = app.otherElements.matching(
      NSPredicate(format: "label BEGINSWITH 'Vertical scroll bar'")
    ).firstMatch
    XCTAssertFalse(line.exists)
    XCTAssertFalse(bar.exists)
    try shoot(app, named: "first-scroll-rest-light")

    drag(app.timelineList, from: 0.6, to: 0.3)
    XCTAssertTrue(line.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(bar.exists)
    try shoot(app, named: "first-scroll-part-light")

    for _ in 0..<2 { drag(app.timelineList, from: 0.8, to: 0.15) }
    XCTAssertTrue(bar.waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "first-scroll-days-light")

    app.showTop()
    XCTAssertTrue(settled(app.buttons["logPump"], enabled: true))
    XCTAssertTrue(bar.waitForNonExistence(timeout: Self.busyTimeout))
  }
}
