import XCTest

/// Only the whole screen shows it: a percentile beside the wrong measurement, curves away from their scale, or labels
/// over each other. Takes the idea's pictures.
extension QuickLogScreenshotTests {
  @MainActor
  func testGrowthPercentiles() throws {
    let board = PanelBoard()
    for (readings, now) in [
      ("one", "2026-11-06T11:53"), ("three", "2026-11-06T11:53"), ("year", "2027-08-06T11:53"),
    ] {
      let app = try openGrowth(readings, now: now)
      tapWhenEnabled(app.buttons["All time"])
      try board.add(app, in: self, "\(readings)-light")
      app.terminate()
    }

    let app = try openGrowth("month", now: "2026-11-27T11:53")
    tapWhenEnabled(app.buttons["Month"])
    try board.add(app, in: self, "month-light")
    app.terminate()
    let pounds = try openGrowth("month", now: "2026-11-27T11:53", units: "imperial")
    for _ in 0..<3 { tapWhenEnabled(pounds.buttons["Previous week"]) }
    element("trendsPlot", in: pounds)
      .coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.4)).tap()
    XCTAssertTrue(pounds.buttons["trendsAllDays"].waitForExistence(timeout: Self.busyTimeout))
    try board.add(pounds, in: self, "week-light")
    pounds.terminate()

    let list = try openGrowth("month", now: "2026-11-27T11:53")
    tapWhenEnabled(list.buttons["Month"])
    showEnd(of: list)
    try board.add(list, in: self, "entries-light")
    list.terminate()

    let unset = try openGrowth("unset", now: "2026-11-06T11:53")
    tapWhenEnabled(unset.buttons["All time"])
    XCTAssertFalse(element("trendsStandards", in: unset).exists)
    try board.add(unset, in: self, "unset-light")
    unset.terminate()

    let large = try openGrowth(
      "month", now: "2026-11-06T11:53",
      extra: [
        Self.contentSizeArgument, UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ])
    tapWhenEnabled(large.buttons["All time"])
    try board.add(large, in: self, "large-light")
    let row = large.buttons.matching(identifier: "trendsRow").firstMatch
    reach(row, in: large.journalScroll)
    try board.add(large, in: self, "large-entries-light")
    try board.attach(to: self, named: "growth-percentiles-pairs-light")
  }

  /// The first weeks, with values beyond both ends of the standards.
  @MainActor
  func testGrowthPercentilesEnds() throws {
    let board = PanelBoard()
    let app = try openGrowth("ends", now: "2026-08-28T11:53")
    tapWhenEnabled(app.buttons["All time"])
    try board.add(app, in: self, "ends-weight-light")
    tapWhenEnabled(app.buttons["Length"])
    try board.add(app, in: self, "ends-length-light")
    showEnd(of: app)
    let rows = app.buttons.matching(identifier: "trendsRow")
    for end in ["1st percentile", "99th percentile"] {
      XCTAssertTrue(
        rows.matching(NSPredicate(format: "label CONTAINS %@", end)).firstMatch.exists, end)
    }
    try board.add(app, in: self, "ends-entries-light")
    try board.attach(to: self, named: "growth-percentiles-ends-light")
  }

  @MainActor
  private func openGrowth(
    _ readings: String, now: String, units: String = "metric", extra: [String] = []
  ) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", now, "-qaPercentiles", readings,
        "-growthUnits", units,
      ] + Self.english + extra)
    tapWhenEnabled(app.tabBars.buttons["Trends"])
    let growth = app.buttons["trendsTab.growth"]
    XCTAssertTrue(growth.waitForExistence(timeout: Self.busyTimeout))
    if !growth.isSelected { tapWhenEnabled(growth) }
    return app
  }

  @MainActor
  private func showEnd(of app: XCUIApplication) {
    for _ in 0..<2 { app.journalScroll.swipeUp() }
    pause(1)
  }
}
