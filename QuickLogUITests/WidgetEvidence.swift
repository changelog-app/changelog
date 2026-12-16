import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testSyntheticWidgets() throws {
    let app = try launchOnFreshSimulator(.light)
    seedJournal(app)
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    XCUIDevice.shared.press(.home)
    try addHomeWidget(on: springboard)
    let home = try widgetShots(on: springboard, row: "Diaper", family: "home-small")

    XCUIDevice.shared.appearance = .light
    try addLockWidget(on: springboard)
    let lock = try widgetShots(on: springboard, row: "Last change", family: "lock-rectangular")
    (home + lock).forEach(add)
  }

  @MainActor
  private func addHomeWidget(on springboard: XCUIApplication) throws {
    springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.86))
      .press(forDuration: 1.5)
    try tap("Edit", on: springboard)
    try tap("Add Widget", on: springboard)
    let search = springboard.searchFields.firstMatch
    try requireVisible(search, "Home widget gallery search")
    search.tap()
    search.typeText("Changelog")
    try tap("Changelog", on: springboard)
    // Changelog offers only systemSmall in the Home Screen gallery.
    try tap("Add Widget", on: springboard)
    try tap("Done", on: springboard)
  }

  @MainActor
  private func addLockWidget(on springboard: XCUIApplication) throws {
    let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0))
    let center = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
    top.press(forDuration: 0.1, thenDragTo: center)
    center.press(forDuration: 1.5)
    try tap("Customize", on: springboard)
    try tap("Lock Screen", on: springboard)
    try tap("Add Widgets", on: springboard)
    try tap("Changelog", on: springboard)
    // The rectangular preview has a second row. An inline preview does not qualify.
    let preview = springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "Last change")).firstMatch
    try requireVisible(preview, "accessoryRectangular preview")
    preview.tap()
    try tap("Close", on: springboard)
    try tap("Done", on: springboard)
    // Leave the wallpaper carousel and return to the Lock Screen surface.
    center.tap()
  }

  @MainActor
  private func widgetShots(
    on springboard: XCUIApplication, row: String, family: String
  ) throws -> [XCTAttachment] {
    let rows = "label CONTAINS %@ AND label CONTAINS %@"
    let times = "label CONTAINS %@ AND NOT (label CONTAINS %@)"
    let widget = springboard.descendants(matching: .any)
      .matching(
        NSPredicate(
          format: "\(rows) AND \(times)", "Feed started", row, "ago", "Not logged")
      ).firstMatch
    return try ["light", "dark"].map { mode in
      XCUIDevice.shared.appearance = mode == "light" ? .light : .dark
      try requireVisible(widget, "\(family) with synthetic feed and diaper times")
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = "widget-\(family)-\(mode)"
      attachment.lifetime = .keepAlways
      return attachment
    }
  }

  @MainActor
  private func tap(_ name: String, on springboard: XCUIApplication) throws {
    let element = springboard.descendants(matching: .any).matching(identifier: name).firstMatch
    try requireVisible(element, name)
    element.tap()
  }

  @MainActor
  private func requireVisible(_ element: XCUIElement, _ step: String) throws {
    try XCTSkipUnless(
      element.waitForExistence(timeout: 10) && element.isHittable,
      "SpringBoard capture blocked: \(step) is not accessible on this simulator.")
  }
}
