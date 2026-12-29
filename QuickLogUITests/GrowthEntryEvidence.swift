import UIKit
import XCTest

/// Pictures of the Growth drawer (#838) and of weights in pounds and ounces, on `QAGrowthFixture`.
extension QuickLogScreenshotTests {
  typealias GrowthPanels = [Palette: [UIImage]]

  @MainActor
  func testGrowthEntry() throws {
    let app = try launchGrowth()
    var strips: GrowthPanels = [:]
    var details: GrowthPanels = [:]
    var places: GrowthPanels = [:]
    openGrowth(in: app)
    try captureGrowthStrips(app, into: &strips)
    try captureEarlierDate(app, into: &details, places: &places)
    try captureGrowthLists(app, into: &details, places: &places)
    relaunchAtAX5(app)
    openGrowth(in: app)
    try captureGrowthAX5(app, into: &details)
    addTrendsBoards(strips, named: "growth-entry-strips", panels: 4)
    addTrendsBoards(details, named: "growth-entry-details", panels: 4)
    addTrendsBoards(places, named: "growth-entry-places", panels: 3)
  }

  @MainActor
  func launchGrowth(_ extra: [String] = []) throws -> XCUIApplication {
    try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-01T09:00", "-qaGrowthFixture", "YES",
        "-growthUnits", "imperial", "-qaFailSaves", "YES",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ] + extra)
  }

  @MainActor
  func openGrowth(in app: XCUIApplication) {
    tapWhenEnabled(app.buttons["logAnything"])
    tapWhenEnabled(app.buttons["logPicker.growth"])
    XCTAssertTrue(app.navigationBars["Growth"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(settled(growthRow("weight", in: app)))
  }

  /// Untouched, all set, typing ounces, invalid.
  @MainActor
  func captureGrowthStrips(_ app: XCUIApplication, into panels: inout GrowthPanels) throws {
    let weight = growthRow("weight", in: app)
    let save = app.buttons["entrySave"]
    XCTAssertEqual(weight.label, "Weight, last reading")
    XCTAssertEqual(weight.value as? String, "9 pounds 3.2 ounces, not set")
    XCTAssertFalse(save.isEnabled, "A last reading must not be saved")
    try growthPanel("untouched", in: app, into: &panels)

    increase("weight", in: app)
    increase("length", in: app)
    typeGrowth("14.5", into: "measurementHead", of: "head", in: app)
    tapWhenEnabled(app.buttons["Done"])
    XCTAssertEqual(weight.value as? String, "9 pounds 4.2 ounces")
    XCTAssertEqual(growthRow("length", in: app).value as? String, "21.25 inches")
    XCTAssertTrue(save.isEnabled)
    try growthPanel("all set", in: app, into: &panels)

    let delete = XCUIKeyboardKey.delete.rawValue
    weight.tap()
    let ounces = app.textFields["measurementOunces"]
    typeFocused(String(repeating: delete, count: 3) + "4.2", into: ounces)
    XCTAssertTrue(app.buttons["Pounds"].exists)
    try growthPanel("typing", in: app, into: &panels)

    ounces.typeText(delete + ".2")
    XCTAssertTrue(ounces.waitForValue("4..2", timeout: 5))
    XCTAssertFalse(save.isEnabled)
    try growthPanel("invalid", in: app, into: &panels)
    app.buttons["Clear weight"].tap()
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 5))
  }

  /// 4200 g on November 29, chosen in the native picker, then saved.
  @MainActor
  func captureEarlierDate(
    _ app: XCUIApplication, into panels: inout GrowthPanels, places: inout GrowthPanels
  ) throws {
    app.buttons["Clear length"].tap()
    app.buttons["Clear head circumference"].tap()
    app.buttons["Metric"].tap()
    typeGrowth("4200", into: "measurementWeight", of: "weight", in: app)
    tapWhenEnabled(app.buttons["Done"])
    tapWhenEnabled(app.buttons["Earlier date"])
    let picker = app.datePickers["growthDatePicker"]
    XCTAssertTrue(picker.waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(picker.buttons["Previous Month"])
    let day = picker.buttons.matching(NSPredicate(format: "label CONTAINS %@", "November 29"))
      .firstMatch
    XCTAssertTrue(settled(day), "The month still moves")
    day.tap()
    XCTAssertTrue(day.wait(for: \.isSelected, toEqual: true, timeout: 5))
    try growthPanel("picker", in: app, into: &places)
    app.navigationBars["Choose a date"].buttons["Done"].tap()
    XCTAssertTrue(app.buttons["Change date"].waitForExistence(timeout: 10))
    let time = app.buttons["whenStepper"].value as? String ?? ""
    XCTAssertTrue(time.hasPrefix("November 29, 2026"), time)
    try growthPanel("earlier date", in: app, into: &panels)
    tapWhenEnabled(app.buttons["entrySave"])
    XCTAssertTrue(app.navigationBars["Growth"].waitForNonExistence(timeout: 10))
    waitForBannerToClear(app)
  }

  /// The Timeline, Trends in November, the editor and an edit that failed.
  @MainActor
  func captureGrowthLists(
    _ app: XCUIApplication, into panels: inout GrowthPanels, places: inout GrowthPanels
  ) throws {
    let label = "Weight 9 pounds 4.2 ounces"
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    XCTAssertTrue(row("timelineRow", labeled: label, in: app).waitForExistence(timeout: 10))
    try growthPanel("timeline", in: app, into: &places)

    tapWhenEnabled(app.tabBars.buttons["Trends"])
    tapWhenEnabled(app.buttons["Growth"])
    tapWhenEnabled(app.buttons["Month"])
    tapWhenEnabled(app.buttons["Previous month"])
    let saved = row("trendsRow", labeled: label, in: app)
    XCTAssertTrue(saved.waitForExistence(timeout: 10))
    var trends: GrowthPanels = [:]
    try growthPanel("trends", in: app, into: &trends)
    tapWhenEnabled(saved)
    XCTAssertTrue(app.navigationBars["Edit measurement"].waitForExistence(timeout: 10))
    XCTAssertEqual(growthRow("length", in: app).value as? String, "Not set")
    XCTAssertFalse(app.buttons["entrySave"].isEnabled, "Nothing changed yet")
    increase("weight", in: app)
    XCTAssertTrue(app.buttons["entrySave"].wait(for: \.isEnabled, toEqual: true, timeout: 5))
    try growthPanel("edit", in: app, into: &panels)
    for (mode, images) in trends { panels[mode, default: []] += images }
    app.buttons["entrySave"].tap()
    let failure = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "Edit: Weight 9 pounds 5.2 ounces"))
    XCTAssertTrue(failure.firstMatch.waitForExistence(timeout: 10))
    try growthPanel("failed edit", in: app, into: &places)
  }

  @MainActor
  func captureGrowthAX5(_ app: XCUIApplication, into panels: inout GrowthPanels) throws {
    increase("weight", in: app, ax5: true)
    XCTAssertEqual(growthRow("weight", in: app).value as? String, "9 pounds 4.2 ounces")
    try growthPanel("ax5", in: app, into: &panels)
  }

  @MainActor
  func growthRow(_ kind: String, in app: XCUIApplication) -> XCUIElement {
    element("growthRow.\(kind)", in: app)
  }

  /// The controls are part of the row's one element, so tap where + is.
  @MainActor
  func increase(_ kind: String, in app: XCUIApplication, ax5: Bool = false) {
    growthRow(kind, in: app)
      .coordinate(withNormalizedOffset: CGVector(dx: ax5 ? 0.72 : 0.9, dy: ax5 ? 0.87 : 0.5)).tap()
  }

  @MainActor
  func growthPanel(
    _ name: String, in app: XCUIApplication, into panels: inout GrowthPanels
  ) throws {
    var images: [Palette: UIImage] = [:]
    try capturePalettes(app, named: name) { shot, mode in images[mode] = shot.image }
    for (mode, image) in images { panels[mode, default: []].append(image) }
  }
}
