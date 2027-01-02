import XCTest

/// Pictures of a time with its day in the edit drawers and a new note (#984). Half past midnight: the entries of the
/// fixture fall on both sides of it.
extension QuickLogScreenshotTests {
  @MainActor
  func testEditTime() throws {
    let app = try launchEditTime(Self.english)
    openEditTime("Bottle, ", in: app)
    let time = element("whenStepper", in: app)
    // The space before AM and PM is a narrow one.
    XCTAssertTrue(time.waitForValue("12:00", "AM, Today"))
    try shoot(app, named: "edit-time-today-light")
    app.buttons["whenEarlier"].tap()
    XCTAssertTrue(time.waitForValue("11:55", "PM, Yesterday"))
    try shoot(app, named: "edit-time-yesterday-light")
    app.buttons["whenLater"].tap()
    XCTAssertTrue(time.waitForValue("12:00", "AM, Today"))
    tapWhenEnabled(app.buttons["entryDone"])

    for (row, field, name) in [
      ("Nursing, ", "startedStepper", "nursing"), ("Diaper, ", "whenStepper", "diaper"),
      ("Pump, ", "startedStepper", "pump"), ("Note: ", "whenStepper", "note"),
      ("Weight ", "whenStepper", "growth"),
    ] {
      openEditTime(row, in: app)
      XCTAssertTrue(element(field, in: app).waitForValue("PM, Yesterday"), name)
      if name == "growth" {
        drag(
          app.scrollViews.containing(.any, identifier: field).firstMatch, from: 0.8, to: 0.3)
      }
      try shoot(app, named: "edit-time-\(name)-light")
      app.buttons["entryDone"].tap()
      XCTAssertTrue(app.buttons["entryDone"].waitForNonExistence(timeout: Self.busyTimeout))
    }
    try captureOlderDay("note", named: "older", in: app)
    tapWhenEnabled(app.buttons["Cancel"])
    try captureOlderDay("growth", named: "older-growth", in: app)
  }

  /// An open drawer keeps its text size: one launch for each.
  @MainActor
  func testEditTimeLargeText() throws {
    let british = ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
    try captureEditTime("xxxl", at: .extraExtraExtraLarge, Self.english, "11:55", "PM, Yesterday")
    try captureEditTime("xxxl-24h", at: .extraExtraExtraLarge, british, "23:55, Yesterday")
    try captureEditTime(
      "ax5", at: .accessibilityExtraExtraExtraLarge, Self.english, "11:55", "PM, Yesterday")
  }

  @MainActor
  private func captureOlderDay(_ kind: String, named name: String, in app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["logAnything"])
    tapWhenEnabled(app.buttons["logPicker.\(kind)"])
    tapWhenEnabled(app.buttons["Earlier date"])
    tapWhenEnabled(app.buttons["Thursday, December 10"])
    XCTAssertTrue(
      element("whenStepper", in: app).waitForValue("AM, Thursday, December 10"))
    tapWhenEnabled(app.buttons["Change date"])
    XCTAssertTrue(element("growthDatePicker", in: app).waitForNonExistence(timeout: 10))
    try shoot(app, named: "edit-time-\(name)-light")
  }

  @MainActor
  private func captureEditTime(
    _ name: String, at size: UIContentSizeCategory, _ region: [String], _ value: String,
    _ rest: String = ""
  ) throws {
    let app = try launchEditTime(region + [Self.contentSizeArgument, size.rawValue])
    openEditTime("Bottle, ", in: app)
    let drawer = app.scrollViews.containing(.any, identifier: "whenStepper").firstMatch
    reach(app.buttons["whenLater"], in: drawer)
    app.buttons["whenEarlier"].tap()
    XCTAssertTrue(
      element("whenStepper", in: app).waitForValue(value, rest.isEmpty ? value : rest))
    if size.isAccessibilityCategory { drag(drawer, from: 0.8, to: 0.3) }
    try shoot(app, named: "edit-time-\(name)-light")
    app.terminate()
  }

  @MainActor
  private func launchEditTime(_ region: [String]) throws -> XCUIApplication {
    try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T00:30", "-qaEntryEditFixture", "YES",
        "-qaInAppTimersOnly",
      ] + region)
  }

  @MainActor
  private func openEditTime(_ label: String, in app: XCUIApplication) {
    XCTAssertTrue(app.timelineList.waitForExistence(timeout: Self.busyTimeout))
    let row = timelineRow(label, in: app)
    for _ in 0..<14 {
      if row.exists, row.isHittable, row.frame.maxY < app.dockTop - 8 { break }
      drag(app.timelineList, from: 0.7, to: 0.3)
    }
    row.tap()
    XCTAssertTrue(app.buttons["entryDone"].waitForExistence(timeout: Self.busyTimeout))
  }
}
