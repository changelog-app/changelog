import XCTest

/// Only the real screen shows it: a log with nothing but entries of a newer version looks empty, or a backup leaves
/// them out without saying so.
extension QuickLogScreenshotTests {
  @MainActor
  func testNewerEntries() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNewerFixture", "empty", "-qaNow", "2026-01-05T12:00",
      ] + Self.english)
    assertNotice(in: app, "Nothing names the unreadable entry")
    XCTAssertFalse(app.staticTexts[XCUIApplication.emptyLog].exists, "The log looks empty")
    XCTAssertTrue(app.buttons["logAnything"].isEnabled)
    try shoot(app, scroll: app.timelineList, named: "newer-empty-light")

    app.showTop()
    logDiaper("wet", in: app)
    waitForBannerToClear(app)
    assertNotice(in: app, "A partly readable log looks complete")

    openSettings("settingsExport", in: app)
    let refusal = element("backupResult", in: app)
    XCTAssertTrue(refusal.waitForExistence(timeout: Self.busyTimeout), "Export said nothing")
    XCTAssertFalse(app.buttons["backupShare"].exists, "Export offers a backup with a gap")
    XCTAssertFalse(element("backupCount", in: app).exists)
    try shoot(app, scroll: app.scrollViews.firstMatch, named: "newer-export-light")
  }

  @MainActor
  private func assertNotice(in app: XCUIApplication, _ failure: String) {
    let notice = element("newerEntriesNotice", in: app)
    XCTAssertTrue(app.timelineList.waitForExistence(timeout: Self.busyTimeout))
    for _ in 0..<8 where !(notice.exists && notice.isHittable) {
      drag(app.timelineList, from: 0.6, to: 0.4)
    }
    XCTAssertTrue(notice.exists && notice.isHittable, failure)
  }
}
