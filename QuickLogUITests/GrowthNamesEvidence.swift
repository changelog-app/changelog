import XCTest

/// Only takes the idea's pictures: percentile names in their lines, and the shade at today.
/// Places, gaps and the fade have unit tests.
extension QuickLogScreenshotTests {
  @MainActor
  func testGrowthNames() throws {
    let board = PanelBoard()
    let band = try openGrowthNames("band", now: "2026-12-24T11:53")
    tapWhenEnabled(band.buttons["All time"])
    try board.add(band, in: self, "names-all-light")
    tapWhenEnabled(band.buttons["Month"])
    try board.add(band, in: self, "names-month-light")
    band.terminate()

    let week = try openGrowthNames("full")
    tapWhenEnabled(week.buttons["Week"])
    tapWhenEnabled(week.buttons["Previous week"])
    element("trendsPlot", in: week)
      .coordinate(withNormalizedOffset: CGVector(dx: 0.63, dy: 0.6)).tap()
    XCTAssertTrue(week.buttons["trendsAllDays"].waitForExistence(timeout: Self.busyTimeout))
    try board.add(week, in: self, "names-week-light")
    week.terminate()

    let pounds = try openGrowthNames("full", units: "imperial")
    tapWhenEnabled(pounds.buttons["All time"])
    try board.add(pounds, in: self, "names-pounds-light")
    pounds.terminate()

    let small = try openGrowthNames(
      "band", now: "2026-12-24T11:53", extra: ["-qaSmallPhone", "YES"])
    tapWhenEnabled(small.buttons["All time"])
    try board.add(small, in: self, "names-small-light")
    small.terminate()
    try board.attach(to: self, named: "growth-names-light")
  }

  @MainActor
  private func openGrowthNames(
    _ readings: String, now: String = "2026-11-06T11:53", units: String = "metric",
    extra: [String] = []
  ) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", now, "-growthUnits", units,
        "-percentileHintHidden", "NO", "-qaPercentiles", readings,
      ] + Self.english + extra)
    tapWhenEnabled(app.tabBars.buttons["Trends"])
    let growth = app.buttons["trendsTab.growth"]
    XCTAssertTrue(growth.waitForExistence(timeout: Self.busyTimeout))
    if !growth.isSelected { tapWhenEnabled(growth) }
    return app
  }
}
