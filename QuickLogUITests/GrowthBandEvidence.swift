import XCTest

/// Only the whole screen shows it: an estimated weight that looks or reads as if it had been measured.
/// Takes the idea's pictures. Limits, numbers and words have unit tests.
extension QuickLogScreenshotTests {
  @MainActor
  func testGrowthBand() throws {
    let board = PanelBoard()
    let app = try openGrowthBand("band")
    tapWhenEnabled(app.buttons["All time"])
    try board.add(app, in: self, "band-all-light")
    element("trendsPlot", in: app).coordinate(withNormalizedOffset: CGVector(dx: 0.57, dy: 0.55))
      .tap()
    XCTAssertTrue(app.buttons["trendsAllDays"].waitForExistence(timeout: Self.busyTimeout))
    try board.add(app, in: self, "band-day-light")
    tapWhenEnabled(app.buttons["trendsAllDays"])
    tapWhenEnabled(app.buttons["Month"])
    try board.add(app, in: self, "band-month-light")
    checkEstimate(in: app)
    app.terminate()
    let week = try openGrowthBand("bandWeek", now: "2026-10-10T11:53", units: "imperial")
    tapWhenEnabled(week.buttons["Week"])
    try board.add(week, in: self, "band-week-light")
    week.terminate()
    let small = try openGrowthBand("band", extra: ["-qaSmallPhone", "YES"])
    tapWhenEnabled(small.buttons["All time"])
    try board.add(small, in: self, "band-small-light")
    small.terminate()
    let large = try openGrowthBand(
      "band",
      extra: [
        Self.contentSizeArgument, UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ])
    tapWhenEnabled(large.buttons["All time"])
    drag(large.journalScroll, from: 0.85, to: 0.2)
    try board.add(large, in: self, "band-large-light")
    drag(large.journalScroll, from: 0.75, to: 0.4)
    try board.add(large, in: self, "band-large-note-light")
    large.terminate()
    try board.attach(to: self, named: "growth-band-light")

    let gains = PanelBoard()
    for (readings, now) in [
      ("three", "2026-11-06T11:53"), ("one", "2026-11-06T11:53"), ("weekLoss", "2026-08-13T11:53"),
    ] {
      let app = try openGrowthBand(readings, now: now)
      tapWhenEnabled(app.buttons["All time"])
      XCTAssertFalse(element("weightBandNote", in: app).exists, readings)
      try gains.add(app, in: self, "gain-\(readings)-light")
      app.terminate()
    }
    try gains.attach(to: self, named: "growth-gain-light")
  }

  /// A tap inside the shade selects an empty day. Neither it nor the whole month speaks a new weight.
  @MainActor
  private func checkEstimate(in app: XCUIApplication) {
    let sentence = "Shaded: where the weight may be today. An estimate, not a weighing."
    let notes = app.staticTexts.matching(NSPredicate(format: "label == %@", sentence))
    let plot = element("trendsPlot", in: app)
    XCTAssertEqual(notes.count, 1)
    XCTAssertEqual(
      plot.value as? String,
      "All days. December 9. Weight 6.3 kilograms, 41st percentile. "
        + "Plus 25 grams a day since October 26.")
    plot.coordinate(withNormalizedOffset: CGVector(dx: 0.61, dy: 0.68)).tap()
    XCTAssertTrue(app.buttons["trendsAllDays"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(plot.value as? String, "Sunday, December 20. Selected. No entries.")
    XCTAssertEqual(notes.count, 1)
    tapWhenEnabled(app.buttons["trendsAllDays"])
    tapWhenEnabled(app.buttons["Length"])
    XCTAssertTrue(notes.firstMatch.waitForNonExistence(timeout: Self.busyTimeout))
  }

  @MainActor
  private func openGrowthBand(
    _ readings: String, now: String = "2026-12-24T11:53", units: String = "metric",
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
