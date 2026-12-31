import XCTest

/// Only the whole screen shows it: words over the curves, a chart that hides the first entry, or a hint that covers
/// it. Takes the idea's pictures. Values and sentences have unit tests.
extension QuickLogScreenshotTests {
  @MainActor
  func testGrowthChart() throws {
    let board = PanelBoard()
    let app = try openGrowthChart("full")
    tapWhenEnabled(app.buttons["All time"])
    try board.add(app, in: self, "all-light")
    tapWhenEnabled(app.buttons["Month"])
    tapWhenEnabled(app.buttons["Previous month"])
    tapWhenEnabled(app.buttons["Length"])
    try board.add(app, in: self, "month-light")
    app.terminate()

    let week = try openGrowthChart("full", units: "imperial")
    selectThursday(in: week)
    try board.add(week, in: self, "week-light")
    week.terminate()

    let both = try openGrowthChart("noDetails")
    tapWhenEnabled(both.buttons["All time"])
    try addHint("Set birth date and sex to see growth percentiles.", of: both, to: board)
    both.terminate()
    let date = try openGrowthChart("noBirthDate")
    tapWhenEnabled(date.buttons["Month"])
    tapWhenEnabled(date.buttons["Previous month"])
    tapWhenEnabled(date.buttons["Length"])
    try addHint("Set birth date to see growth percentiles.", of: date, to: board)
    date.terminate()
    let sex = try openGrowthChart("noSex", units: "imperial")
    tapWhenEnabled(sex.buttons["Month"])
    tapWhenEnabled(sex.buttons["Previous month"])
    tapWhenEnabled(sex.buttons["Head size"])
    try addHint("Set sex to see growth percentiles.", of: sex, to: board)
    sex.terminate()

    let small = try openGrowthChart("full", units: "imperial", extra: ["-qaSmallPhone", "YES"])
    try board.add(small, in: self, "small-light")
    small.terminate()
    let large = try openGrowthChart("noDetails", hintHidden: true, extra: Self.largestText)
    tapWhenEnabled(large.buttons["All time"])
    XCTAssertFalse(large.buttons["percentileHint"].exists)
    drag(large.journalScroll, from: 0.85, to: 0.2)
    try board.add(large, in: self, "large-light")
    large.terminate()
    let empty = try openGrowthChart(nil)
    try board.add(empty, in: self, "empty-light")
    try board.attach(to: self, named: "growth-chart-light")
  }

  @MainActor
  func testGrowthChartStates() throws {
    let board = PanelBoard()
    let more = PanelBoard()
    let app = try openGrowthChart("full")
    tapWhenEnabled(app.buttons["All time"])
    try board.add(app, in: self, "states-all-light")
    tapWhenEnabled(app.buttons["Month"])
    try board.add(app, in: self, "states-month-light")
    tapWhenEnabled(app.buttons["Week"])
    selectThursday(in: app)
    try board.add(app, in: self, "states-week-light")
    tapDay(5, in: app)
    try more.add(app, in: self, "more-empty-day-light")
    tapWhenEnabled(app.buttons["trendsAllDays"])
    tapWhenEnabled(app.buttons["Head size"])
    try more.add(app, in: self, "more-other-fields-light")
    addWeightToday(in: app)
    try more.add(app, in: self, "more-same-day-light")
    app.terminate()

    let loss = try openGrowthChart("loss", now: "2026-08-08T11:53")
    try board.add(loss, in: self, "states-loss-light")
    loss.terminate()
    let hint = try openGrowthChart("noDetails")
    tapWhenEnabled(hint.buttons["All time"])
    try board.add(hint, in: self, "states-hint-light")
    tapWhenEnabled(hint.buttons["percentileHint"])
    XCTAssertTrue(hint.buttons["birthDetailDone"].waitForExistence(timeout: Self.busyTimeout))
    pause(1)
    try more.add(hint, in: self, "more-drawer-light")
    hint.terminate()

    let typo = try openGrowthChart("typo")
    try more.add(typo, in: self, "more-typo-week-light")
    tapWhenEnabled(typo.buttons["All time"])
    try more.add(typo, in: self, "more-typo-all-light")
    typo.terminate()

    let small = try openGrowthChart("full", extra: ["-qaSmallPhone", "YES"])
    tapWhenEnabled(small.buttons["All time"])
    try board.add(small, in: self, "states-small-light")
    small.terminate()
    let large = try openGrowthChart("full", extra: Self.largestText)
    drag(large.journalScroll, from: 0.85, to: 0.2)
    try board.add(large, in: self, "states-large-light")
    drag(large.journalScroll, from: 0.75, to: 0.3)
    try board.add(large, in: self, "states-large-entries-light")
    large.terminate()
    let pounds = try openGrowthChart("full", units: "imperial")
    try board.add(pounds, in: self, "states-pounds-light")
    try board.attach(to: self, named: "growth-chart-states-light")
    try more.attach(to: self, named: "growth-chart-more-light")
  }

  private static var largestText: [String] {
    [contentSizeArgument, UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
  }

  @MainActor
  private func openGrowthChart(
    _ readings: String?, now: String = "2026-11-06T11:53", units: String = "metric",
    hintHidden: Bool = false, extra: [String] = []
  ) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", now, "-growthUnits", units,
        "-percentileHintHidden", hintHidden ? "YES" : "NO",
      ] + (readings.map { ["-qaPercentiles", $0] } ?? []) + Self.english + extra)
    tapWhenEnabled(app.tabBars.buttons["Trends"])
    let growth = app.buttons["trendsTab.growth"]
    XCTAssertTrue(growth.waitForExistence(timeout: Self.busyTimeout))
    if !growth.isSelected { tapWhenEnabled(growth) }
    return app
  }

  /// A second weight on November 6: both rows then show their time.
  @MainActor
  private func addWeightToday(in app: XCUIApplication) {
    tapWhenEnabled(app.buttons["Next week"])
    tapWhenEnabled(app.buttons["Weight"])
    tapWhenEnabled(app.buttons["addMeasurement"])
    tapWhenEnabled(element("growthRow.weight", in: app))
    let weight = app.textFields["measurementWeight"]
    XCTAssertTrue(weight.waitForExistence(timeout: Self.busyTimeout))
    typeFocused("5800", into: weight)
    tapWhenEnabled(app.buttons["entrySave"])
    XCTAssertTrue(app.buttons["entrySave"].waitForNonExistence(timeout: Self.busyTimeout))
    pause(1)
  }

  @MainActor
  private func addHint(_ words: String, of app: XCUIApplication, to board: PanelBoard) throws {
    let hint = app.buttons["percentileHint"]
    XCTAssertTrue(hint.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(hint.label, words)
    try board.add(app, in: self, "hint-\(words.count)-light")
  }

  /// October 29, in the week before.
  @MainActor
  private func selectThursday(in app: XCUIApplication) {
    tapWhenEnabled(app.buttons["Previous week"])
    tapDay(4, in: app)
    XCTAssertTrue(app.buttons["trendsAllDays"].waitForExistence(timeout: Self.busyTimeout))
  }

  /// A week from edge to edge.
  @MainActor
  private func tapDay(_ index: Int, in app: XCUIApplication) {
    let across = 0.03 + 0.94 * (Double(index) + 0.5) / 7
    element("trendsPlot", in: app)
      .coordinate(withNormalizedOffset: CGVector(dx: across, dy: 0.6)).tap()
  }
}
