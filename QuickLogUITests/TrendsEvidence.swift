import UIKit
import XCTest

/// Trends (#801) on the synthetic history of `QATrendsFixture`, in launches the nursing split already makes.
extension QuickLogScreenshotTests {
  /// Two boards: the approved week and month of each category, then the other one of each.
  @MainActor
  func captureTrends(_ app: XCUIApplication) throws {
    var lanes: [Palette: [UIImage]] = [:]
    var periods: [Palette: [UIImage]] = [:]
    tapWhenEnabled(app.buttons["Cancel"])  // The entry editor.
    openTrends(app)
    for _ in 0..<4 { tapWhenEnabled(app.buttons["Previous week"]) }
    selectTrendsDay(3, of: 7, in: app)
    assertTrends("Thu, Nov 5, 240 mL", in: app)
    try captureTrendsPanel("1,350 mL", in: app, into: &lanes)
    tapWhenEnabled(app.buttons["Diapers"])
    XCTAssertFalse(app.buttons["trendsAllDays"].exists, "Another category keeps the day")
    try captureTrendsPanel("40 diapers", in: app, into: &lanes)
    tapWhenEnabled(app.buttons["Month"])
    tapWhenEnabled(app.buttons["Feeding"])
    try captureTrendsPanel("Bottle", in: app, into: &periods)
    tapWhenEnabled(app.buttons["Diapers"])
    try captureTrendsPanel("diapers", in: app, into: &periods)
    tapWhenEnabled(app.buttons["Pumping"])
    selectTrendsDay(29, of: 30, in: app)
    assertTrends("Mon, Nov 30, 150 mL", in: app)
    try captureTrendsPanel("30 pumping sessions", in: app, into: &lanes)
    tapWhenEnabled(app.buttons["Growth"])
    try captureTrendsPanel("5.2 kilograms", in: app, into: &lanes)
    tapWhenEnabled(app.buttons["Week"])
    tapWhenEnabled(app.buttons["Next week"])
    tapWhenEnabled(app.buttons["Pumping"])
    try captureTrendsPanel("Nov 2", in: app, headline: "trendsRange", into: &periods)
    tapWhenEnabled(app.buttons["Growth"])
    try captureTrendsPanel("4.9 kilograms", in: app, into: &periods)
    addTrendsBoards(lanes, named: "trends-lanes", panels: 4)
    addTrendsBoards(periods, named: "trends-periods", panels: 4)
  }

  /// A log that starts mid-week with a missing amount, an empty day and an empty week.
  @MainActor
  func captureTrendsStates(
    _ app: XCUIApplication, ax5: Bool, into panels: inout [Palette: [UIImage]]
  ) throws {
    guard !ax5 else { return try captureTrendsAtAX5(app, into: &panels) }
    openTrends(app)
    for _ in 0..<6 { tapWhenEnabled(app.buttons["Previous week"]) }
    selectTrendsDay(6, of: 7, in: app)
    XCTAssertEqual(
      element("trendsFootnote", in: app).label, "Log starts Oct 21 · 1 bottle without an amount")
    try captureTrendsPanel("12 fl oz", in: app, into: &panels)
    tapWhenEnabled(app.buttons["Pumping"])
    selectTrendsDay(4, of: 7, in: app)
    assertTrends("Fri, Oct 23, No pumping sessions", in: app)
    try captureTrendsPanel("11 fl oz", in: app, into: &panels)
    tapWhenEnabled(app.buttons["Growth"])
    tapWhenEnabled(app.buttons["Previous week"])
    XCTAssertTrue(app.buttons["Go to first week"].isHittable)
    try captureTrendsPanel("No readings", in: app, into: &panels)
  }

  @MainActor
  private func captureTrendsAtAX5(
    _ app: XCUIApplication, into panels: inout [Palette: [UIImage]]
  ) throws {
    openTrends(app)
    tapWhenEnabled(app.buttons["Pumping"])
    for _ in 0..<6 { tapWhenEnabled(app.buttons["Previous week"]) }
    let plot = element("trendsPlot", in: app)
    XCTAssertTrue(plot.waitForExistence(timeout: Self.busyTimeout))
    let top = app.navigationBars["Trends"].frame.maxY
    for _ in 0..<6 where plot.frame.minY > top + 60 {
      let travel = min(0.3, (plot.frame.minY - top - 30) / app.journalScroll.frame.height)
      drag(app.journalScroll, from: 0.7, to: 0.7 - travel)
    }
    XCTAssertGreaterThanOrEqual(plot.frame.minY, top, "The plot scrolled out of view")
    selectTrendsDay(5, of: 7, in: app, scale: false)
    assertTrends("Sat, Oct 24, 4 fl oz", in: app)
    try captureTrendsPanel("Oct 24", in: app, headline: "trendsListHeader", into: &panels)
  }

  @MainActor
  func addTrendsBoards(_ panels: [Palette: [UIImage]], named name: String, panels count: Int) {
    for mode in [Palette.light, .dark] {
      let images = panels[mode] ?? []
      XCTAssertEqual(images.count, count, "\(name)-\(mode)")
      addNursingSplitBoard(images, named: "\(name)-\(mode)", mode: mode)
    }
  }

  @MainActor
  private func openTrends(_ app: XCUIApplication) {
    tapWhenEnabled(app.tabBars.buttons["Trends"])
    XCTAssertTrue(app.navigationBars["Trends"].waitForExistence(timeout: Self.busyTimeout))
  }

  /// The plot is one element and its frame includes the scale on the right, 39 pt. Not for a weight in pounds.
  @MainActor
  private func selectTrendsDay(
    _ index: Int, of days: Int, in app: XCUIApplication, scale: Bool = true
  ) {
    let plot = element("trendsPlot", in: app)
    XCTAssertTrue(plot.waitForExistence(timeout: Self.busyTimeout))
    let width = plot.frame.width - (scale ? 39 : 0)
    let middle = width * (CGFloat(index) + 0.5) / CGFloat(days)
    plot.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: middle, dy: 40)).tap()
    let value = plot.value as? String ?? ""
    XCTAssertTrue(value.contains(". Selected. "), value)
  }

  @MainActor
  private func assertTrends(_ day: String, in app: XCUIApplication) {
    let label = element("trendsListHeader", in: app).label
    XCTAssertTrue(label.hasPrefix(day), label)
  }

  @MainActor
  private func captureTrendsPanel(
    _ text: String, in app: XCUIApplication, headline: String = "trendsHeadline",
    into panels: inout [Palette: [UIImage]]
  ) throws {
    let label = element(headline, in: app).label
    XCTAssertTrue(label.contains(text), label)
    var images: [Palette: UIImage] = [:]
    try capturePalettes(app, named: "trends \(text)") { shot, mode in images[mode] = shot.image }
    for (mode, image) in images { panels[mode, default: []].append(image) }
  }
}
