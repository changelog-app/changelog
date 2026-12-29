import XCTest

extension QuickLogScreenshotTests {
  /// Every log button opens its drawer, and Today names each new entry with Undo and Edit.
  @MainActor
  func testLogDrawers() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-syntheticJournal", "-syntheticKeepSavedBanner", "-AppleLanguages", "(en)",
        "-AppleLocale", "en_US",
      ])
    try captureDiaperDrawer(app, size: "")
    try captureBottleAndPumpMessages(app)
    try captureNursingMessages(app)
    relaunchAtAX5(app)
    try captureDiaperDrawer(app, size: "ax5-")
    try captureLargestNursing(app)
  }

  @MainActor
  private func captureDiaperDrawer(_ app: XCUIApplication, size: String) throws {
    tapWhenEnabled(app.buttons["logDiaper"])
    XCTAssertTrue(app.buttons["saveDiaper"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(app.buttons["Mixed"].isSelected)
    try shoot(app, named: "drawer-light-\(size)diaper")
    app.saveDiaper("Wet")
    try captureMessage("Wet diaper saved", in: app, named: "message-light-\(size)diaper")
  }

  @MainActor
  private func captureBottleAndPumpMessages(_ app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["logBottle"])
    tapWhenEnabled(app.buttons["Formula"])
    enterAmount("120", in: app)
    tapWhenEnabled(app.buttons["saveBottle"])
    try captureMessage("Bottle saved, formula", in: app, named: "message-light-bottle")
    tapWhenEnabled(app.buttons["logPump"])
    enterAmount("90", in: app, field: "pumpAmount")
    tapWhenEnabled(app.buttons["savePump"])
    try captureMessage("Pump saved, 90 mL", in: app, named: "message-light-pump")
  }

  @MainActor
  private func captureNursingMessages(_ app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["logNursing"])
    tapWhenEnabled(app.buttons["Past feed"])
    for side in ["Left", "Right", "Both"] { XCTAssertFalse(app.buttons[side].isSelected, side) }
    tapWhenEnabled(app.buttons["Left"])
    tapWhenEnabled(app.buttons["saveFeed"])
    try captureMessage("Feed saved", in: app, named: "message-light-past-feed")

    tapWhenEnabled(app.buttons["logNursing"])
    XCTAssertTrue(app.buttons["startNursing"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(app.buttons["Right"].isSelected, "The next side is not selected")
    try shoot(app, named: "drawer-light-nursing")
    app.startNursing("Right")
    try captureMessage("Feed started", in: app, named: "message-light-nursing-start")
    tapWhenEnabled(app.buttons["stopNursing"])
    try captureMessage("Feed saved", in: app, named: "message-light-nursing-stop")
  }

  @MainActor
  private func captureLargestNursing(_ app: XCUIApplication) throws {
    let nursing = app.buttons["logNursing"]
    for _ in 0..<4 where !nursing.isHittable { app.scrollViews.firstMatch.swipeUp() }
    tapWhenEnabled(nursing)
    XCTAssertTrue(app.buttons["Left"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "drawer-light-ax5-nursing")
    tapWhenEnabled(app.buttons["Cancel"])
  }

  @MainActor
  private func captureMessage(
    _ title: String, in app: XCUIApplication, named name: String
  ) throws {
    assertSaved(title, in: app)
    for id in ["bannerUndo", "bannerEdit"] {
      XCTAssertTrue(
        app.buttons[id].wait(for: \.isEnabled, toEqual: true, timeout: Self.busyTimeout), id)
    }
    try shoot(app, named: name)
  }
}
