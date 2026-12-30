import XCTest

/// Only the running app shows it: an entry stays on this iPhone and nobody is told, or Retry doesn't send it.
extension QuickLogScreenshotTests {
  @MainActor
  func testUnsentEntry() throws {
    let app = try openCaregivers(
      role: "owner",
      extra: ["-qaSeedSharingPeer", "YES", "-qaSyncOutage", "YES", "-qaSyncOffline", "YES"])
    for id in ["caregiverCreate", "caregiverSubmit"] { tapWhenEnabled(app.buttons[id]) }
    let offline = app.buttons["offlineSync"]
    XCTAssertTrue(element("caregiverOwner", in: app).waitForExistence(timeout: Self.busyTimeout))
    goBack(from: "Caregivers", in: app)
    closeSettings(in: app)
    logDiaper("wet", in: app)
    XCTAssertTrue(offline.waitForExistence(timeout: Self.busyTimeout), "Nothing says offline")
    waitForBannerToClear(app)
    app.showEntries()
    let unsent = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "value CONTAINS %@", "Not synced yet")).firstMatch
    XCTAssertTrue(unsent.waitForExistence(timeout: Self.busyTimeout), "The entry looks sent")
    try shoot(app, scroll: app.timelineList, named: "sync-light-offline-timeline")

    tapWhenEnabled(offline)
    let retry = app.buttons["caregiverRetrySync"]
    XCTAssertTrue(retry.waitForExistence(timeout: Self.busyTimeout))
    let page = app.scrollViews.firstMatch
    reach(retry, in: page)
    try shoot(app, scroll: page, named: "sync-light-offline-caregivers")
    tapWhenEnabled(retry)
    XCTAssertTrue(
      element("caregiverSharingStatus", in: app).waitForExistence(timeout: Self.busyTimeout),
      "Retry did not sync")
    goBack(from: "Caregivers", in: app)
    XCTAssertTrue(offline.waitForNonExistence(timeout: Self.busyTimeout))
    app.showEntries()
    revealRow(timelineRow("Diaper, wet", in: app), in: app)
    XCTAssertTrue(unsent.waitForNonExistence(timeout: Self.busyTimeout), "Still not sent")
  }
}
