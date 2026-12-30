import XCTest

/// Values typed in place, without Done (#881).
extension QuickLogScreenshotTests {
  @MainActor
  func testDrawerTyping() throws {
    let app = try launchForDrawerTyping()
    try captureBottleTyping(in: app)
    try capturePumpTyping(in: app)
    try captureGrowthTyping(in: app)
    try captureEditorTyping(in: app)
    try captureShortcutTyping(in: app)
    try captureLargestTyping(in: app)
  }

  @MainActor
  func launchForDrawerTyping() throws -> XCUIApplication {
    try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T15:00", "-qaDayLineFixture", "YES",
        "-qaCustomizeSuite", UUID().uuidString, "-growthUnits", "imperial",
      ] + Self.english)
  }

  @MainActor
  func captureBottleTyping(in app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["logBottle"])
    enterAmount("95", in: app)
    try shoot(app, named: "drawer-typing-bottle-light")

    let field = app.textFields["bottleAmount"]
    let delete = XCUIKeyboardKey.delete.rawValue
    field.typeText(delete + delete + "900")
    XCTAssertFalse(app.buttons["saveBottle"].isEnabled)
    try shoot(app, named: "drawer-typing-wrong-light")
    field.typeText(delete + delete + delete + "85")
    XCTAssertTrue(app.keyboards.firstMatch.exists)
    app.buttons["saveBottle"].tap()
    XCTAssertTrue(app.buttons["saveBottle"].waitForNonExistence(timeout: Self.busyTimeout))
    assertOneRow("85 milliliters", in: app)
  }

  @MainActor
  func capturePumpTyping(in app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["logPump"])
    enterAmount("95", in: app, field: "pumpAmount")
    try shoot(app, named: "drawer-typing-pump-light")
    tapWhenEnabled(app.buttons["Cancel"])
    XCTAssertTrue(app.buttons["savePump"].waitForNonExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(timelineRow("95 milliliters", in: app).exists, "Closing logged an entry")
  }

  @MainActor
  func captureGrowthTyping(in app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["logAnything"])
    tapWhenEnabled(app.buttons["logPicker.growth"])
    tapWhenEnabled(element("growthRow.weight", in: app))
    let pounds = app.textFields["measurementPounds"]
    assertTyping(in: pounds)
    pounds.typeText("9")
    tapWhenEnabled(app.buttons["Ounces"])
    let ounces = app.textFields["measurementOunces"]
    assertTyping(in: ounces)
    ounces.typeText("3.2")
    try shoot(app, named: "drawer-typing-growth-light")

    endTyping(at: "WEIGHT", in: app)
    XCTAssertEqual(
      element("growthRow.weight", in: app).value as? String, "9 pounds 3.2 ounces")
    tapWhenEnabled(app.buttons["Earlier date"])
    XCTAssertTrue(element("growthDatePicker", in: app).waitForExistence(timeout: 10))
    app.buttons["Thursday, December 10"].tap()
    XCTAssertTrue(app.buttons["Change date"].waitForExistence(timeout: 10))
    try shoot(app, named: "drawer-typing-calendar-light")
    endTyping(at: "WHEN", in: app)
    XCTAssertTrue(element("growthDatePicker", in: app).waitForNonExistence(timeout: 10))
    tapWhenEnabled(app.buttons["Cancel"])
  }

  @MainActor
  func captureEditorTyping(in app: XCUIApplication) throws {
    let row = timelineRow("85 milliliters", in: app)
    revealRow(row, in: app)
    row.tap()
    enterAmount("900", in: app, field: "entryAmount")
    try shoot(app, named: "drawer-typing-editor-light")
    tapWhenEnabled(app.buttons["entryDone"])
    XCTAssertTrue(row.waitForExistence(timeout: Self.busyTimeout))
  }

  @MainActor
  func captureShortcutTyping(in app: XCUIApplication) throws {
    openSettings("settingsBottleShortcuts", in: app)
    let amount = app.textFields["bottleShortcut1"]
    typeFocused("0", into: amount)
    try shoot(app, named: "drawer-typing-amounts-light")
    goBack(from: "Bottle amount shortcuts", in: app)

    openSettings("settingsTimeShortcuts", in: app)
    tapWhenEnabled(app.buttons["timeShortcut2"])
    tapWhenEnabled(app.buttons["Custom…"])
    let minutes = app.textFields["timeShortcutMinutes"]
    assertTyping(in: minutes)
    minutes.typeText("130")
    try shoot(app, named: "drawer-typing-minutes-light")
    goBack(from: "Time shortcuts", in: app)
    closeSettings(in: app)
  }

  @MainActor
  func captureLargestTyping(in app: XCUIApplication) throws {
    relaunchAtAX5(app)
    tapWhenEnabled(app.buttons["logBottle"])
    enterAmount("900", in: app)
    try shoot(app, named: "drawer-typing-ax5-light")
  }
}
