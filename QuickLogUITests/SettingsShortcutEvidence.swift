import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func captureOunceShortcuts(_ palette: Palette) throws {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "-AppleLocale", "en_US", "-bottleVolumeUnit", "fluidOunces",
      ])
    tapWhenEnabled(app.buttons["settings"])
    add(try captureBottleShortcuts(app, palette, unit: "fl oz", stem: "floz"))
    app.terminate()
  }

  @MainActor
  func captureBottleShortcuts(
    _ app: XCUIApplication, _ palette: Palette, unit: String, stem: String
  ) throws -> XCTAttachment {
    let bottle = app.buttons["settingsBottleShortcuts"]
    let settings = app.scrollViews["settingsScroll"]
    for _ in 0..<5 where !bottle.isHittable { drag(settings, from: 0.65, to: 0.35) }
    tapWhenEnabled(bottle)
    let heading = app.staticTexts.matching(
      NSPredicate(format: "label ==[c] %@", "Amounts (\(unit))"))
    XCTAssertTrue(heading.firstMatch.waitForExistence(timeout: Self.busyTimeout))
    let values = unit == "mL" ? ["60", "90", "120"] : ["2.5", "3", "3.5"]
    for (index, value) in values.enumerated() {
      let field = app.textFields["bottleShortcut\(index + 1)"]
      XCTAssertEqual(field.label, "Shortcut \(index + 1), \(unit)")
      XCTAssertEqual(field.value as? String, value)
    }
    let shot = try capture(
      app, scroll: app.scrollViews.firstMatch,
      named: "settings-bottle-shortcuts-\(stem)-\(palette.rawValue)",
      palette: palette)
    tapWhenEnabled(app.navigationBars["Bottle amount shortcuts"].buttons.firstMatch)
    return shot
  }
}
