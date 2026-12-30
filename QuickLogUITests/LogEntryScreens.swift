import XCTest

/// Only the whole way shows it: an entry is lost, saved twice or saved as something else between its button and the
/// file, or a drawer can't be opened or saved.
extension QuickLogScreenshotTests {
  @MainActor
  func testEveryKindOfEntry() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaInAppTimersOnly", "-growthUnits", "metric",
      ] + Self.english)
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: Self.busyTimeout))
    assertEmptyLog(in: app)
    try logFromButtons(app)
    try logFromPicker(app)

    tapWhenEnabled(app.buttons["logNursing"])
    tapWhenEnabled(app.buttons["nursingPast"])
    save(with: "saveFeed", in: app)
    waitForBannerToClear(app)
    tapWhenEnabled(app.buttons["logNursing"])
    XCTAssertTrue(app.buttons["startNursing"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "log-sheets-light-nursing-start")
    app.startNursing("Left")
    let feed = element("runningFeed", in: app)
    XCTAssertTrue(feed.waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.buttons["switchSide"])
    waitForRunningSide("right", in: app)

    // From the file: a feed that runs, and everything logged before it.
    app.terminate()
    app.launch()
    waitForRunningSide("right", in: app)
    stopNursing(in: app)
    waitForBannerToClear(app)
    app.showEntries()
    // Which sides it names depends on how fast this Mac was: under 10 seconds a side counts as a correction.
    let timed = timelineRows("Nursing", in: app)
      .matching(NSPredicate(format: "NOT label CONTAINS '10 minutes'"))
    revealRow(timed.firstMatch, in: app)
    XCTAssertEqual(timed.count, 1, "The feed with the timer")
    for text in [
      "Quiet afternoon.", "4.2 kilograms", "90 milliliters", "wet", "Nursing, 10 minutes",
    ] {
      assertOneRow(text, in: app)
    }
    assertOneRow("120 milliliters, formula", in: app)
  }

  @MainActor
  private func logFromButtons(_ app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["logBottle"])
    // Without an identifier. A second tap on the chosen milk removes it.
    let formula = app.buttons["Formula"]
    XCTAssertTrue(formula.waitForExistence(timeout: Self.busyTimeout))
    if !formula.isSelected { tapWhenEnabled(formula) }
    enterAmount("120", in: app)
    endTyping(in: app)
    tapWhenEnabled(app.buttons["whenEarlier"])
    try shoot(app, named: "log-sheets-light-bottle")
    let before = fiveMinutesAgo()
    save(with: "saveBottle", in: app)
    let expected = [before, fiveMinutesAgo()]
    app.showEntries()
    let row = timelineRow("120 milliliters", in: app)
    XCTAssertTrue(row.waitForExistence(timeout: Self.busyTimeout))
    let time = row.value as? String ?? ""
    XCTAssertTrue(expected.contains(time), "Saved at \(time), chosen \(expected)")
    app.showTop()

    tapWhenEnabled(app.buttons["logDiaper"])
    XCTAssertTrue(app.buttons["saveDiaper"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "log-sheets-light-diaper")
    app.saveDiaper("wet")

    tapWhenEnabled(app.buttons["logPump"])
    enterAmount("90", in: app, field: "pumpAmount")
    endTyping(in: app)
    try shoot(app, named: "log-sheets-light-pump")
    save(with: "savePump", in: app)
  }

  private func fiveMinutesAgo() -> String {
    Date.now.addingTimeInterval(-300).formatted(
      Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(identifier: "en_US")))
  }

  /// Growth and notes have no button on Today.
  @MainActor
  private func logFromPicker(_ app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["logAnything"])
    let growth = app.buttons["logPicker.growth"]
    XCTAssertTrue(growth.waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "log-sheets-light-picker")
    tapWhenEnabled(growth)
    tapWhenEnabled(element("growthRow.weight", in: app))
    let weight = app.textFields["measurementWeight"]
    XCTAssertTrue(weight.waitForExistence(timeout: Self.busyTimeout))
    typeFocused("4200", into: weight)
    try shoot(app, named: "log-sheets-light-growth")
    save(with: "entrySave", in: app)

    tapWhenEnabled(app.buttons["logAnything"])
    tapWhenEnabled(app.buttons["logPicker.note"])
    typeFocused("Quiet afternoon.", into: element("noteText", in: app))
    save(with: "entrySave", in: app)
  }

  @MainActor
  private func save(with id: String, in app: XCUIApplication) {
    let save = app.buttons[id]
    tapWhenEnabled(save)
    XCTAssertTrue(save.waitForNonExistence(timeout: Self.busyTimeout), "\(id) left its drawer open")
  }

  @MainActor
  private func waitForRunningSide(_ side: String, in app: XCUIApplication) {
    let feed = app.descendants(matching: .any).matching(identifier: "runningFeed")
      .matching(NSPredicate(format: "label CONTAINS[c] %@", side)).firstMatch
    XCTAssertTrue(feed.waitForExistence(timeout: Self.busyTimeout), "No feed runs on the \(side)")
  }
}
