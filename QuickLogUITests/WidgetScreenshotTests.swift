import XCTest

final class WidgetScreenshotTests: XCTestCase {
  @MainActor
  func testSyntheticWidgets() throws {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(env["FRESH_WIDGET_SIMULATOR"] == "1", "Requires a fresh widget simulator.")
    let app = try launchOnFreshSimulator(.light, gate: "FRESH_WIDGET_SIMULATOR")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    XCUIDevice.shared.press(.home)
    assertNoWidget(on: springboard, row: "Diaper")
    showCoverSheet(on: springboard)
    assertNoWidget(on: springboard, row: "Last change")

    app.activate()
    let seedStart = Date()
    seedJournal(app)
    XCUIDevice.shared.press(.home)

    try addHomeWidget(on: springboard)
    try capture(on: springboard, row: "Diaper", family: "home", mode: "light", since: seedStart)
    try addLockWidget(on: springboard)
    try capture(
      on: springboard, row: "Last change", family: "lock", mode: "light", since: seedStart)
    // Place once, capture both appearances: a second fresh simulator costs a 7-11 min
    // first-boot migration (coordinator 2026-12-16: widgets run in ci-ios-screens).
    // Widgets follow the system.
    XCUIDevice.shared.appearance = .dark
    settle()
    try capture(on: springboard, row: "Last change", family: "lock", mode: "dark", since: seedStart)
    XCUIDevice.shared.press(.home)
    settle()
    try capture(on: springboard, row: "Diaper", family: "home", mode: "dark", since: seedStart)
  }

  /// Let SpringBoard finish redrawing after an editor, appearance, or screen change.
  @MainActor
  private func settle() {
    _ = XCTWaiter.wait(for: [XCTestExpectation(description: "redraw")], timeout: 2)
  }

  @MainActor
  private func assertNoWidget(on springboard: XCUIApplication, row: String) {
    XCTAssertFalse(label("Care times", on: springboard).exists, "Care times already placed")
    XCTAssertFalse(widget(on: springboard, row: row).exists, "Care times already shows data")
    XCTAssertFalse(emptyWidget(on: springboard).exists, "Care times already placed without data")
  }

  @MainActor
  private func addHomeWidget(on springboard: XCUIApplication) throws {
    springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.86))
      .press(forDuration: 1.5)
    let done = label("Done", on: springboard)
    _ = done.wait(for: \.isHittable, toEqual: true, timeout: 10)
    try requireVisible(done, "Done", on: springboard, family: "home", wait: false)
    let addWidget = label("Add Widget", on: springboard)
    try openMenu("Edit", revealing: addWidget, step: "Add Widget", on: springboard, family: "home")
    addWidget.tap()
    let search = springboard.searchFields.firstMatch
    try requireVisible(search, "widget gallery search", on: springboard, family: "home")
    search.tap()
    search.typeText("Changelog")
    try tapGalleryResult(on: springboard, family: "home")
    // Changelog offers only systemSmall in the Home Screen gallery.
    try tap("Add Widget", on: springboard, family: "home")
    try tap("Done", on: springboard, family: "home")
  }

  @MainActor
  private func showCoverSheet(on springboard: XCUIApplication) {
    let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0))
    let end = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.9))
    top.press(forDuration: 0.1, thenDragTo: end)
  }

  @MainActor
  private func addLockWidget(on springboard: XCUIApplication) throws {
    showCoverSheet(on: springboard)
    let center = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
    center.press(forDuration: 1.5)
    let reticleID = "grouped-widgets-reticle-view"
    let reticle = springboard.buttons[reticleID]
    let editorOrChoice = springboard.descendants(matching: .any).matching(
      NSPredicate(format: "identifier == %@ OR label MATCHES %@", reticleID, #"\s*Lock Screen\s*"#)
    ).firstMatch
    try openMenu(
      "Customize", revealing: editorOrChoice, step: "Lock Screen editor or choice",
      on: springboard, family: "lock")
    let choice = label("Lock Screen", on: springboard)
    if !reticle.exists, choice.exists {
      try requireVisible(choice, "Lock Screen", on: springboard, family: "lock", wait: false)
      choice.tap()
    }
    try requireVisible(reticle, "widget reticle", on: springboard, family: "lock")
    reticle.tap()
    try tapGalleryResult(on: springboard, family: "lock")
    let preview = springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "Last change")).firstMatch
    try requireVisible(preview, "accessoryRectangular preview", on: springboard, family: "lock")
    preview.tap()
    try tap("Close", on: springboard, family: "lock")
    let done = springboard.buttons["editing-done"]
    try requireVisible(done, "editor Done", on: springboard, family: "lock")
    done.tap()
    center.tap()
  }

  @MainActor
  private func capture(
    on springboard: XCUIApplication, row: String, family: String, mode: String,
    since seedStart: Date
  ) throws {
    let placed = widget(on: springboard, row: row)
    if !placed.waitForExistence(timeout: 10) || !placed.isHittable {
      if emptyWidget(on: springboard).exists {
        XCTFail("Placed but empty: \(family)\n\(springboard.debugDescription)")
      }
      try requireVisible(placed, "installed widget", on: springboard, family: family, wait: false)
    }
    let combined = placed.label
    XCTAssertFalse(combined.contains("Not logged"), "Placed but empty: \(family)\n\(combined)")
    let rows =
      combined.components(separatedBy: "Feed started").last?
      .components(separatedBy: row) ?? []
    // Allow whole-minute rounding, but never accept the gallery's 8 min / 45 min sample.
    let limit = min(300, Date().timeIntervalSince(seedStart) + 60)
    XCTAssertEqual(rows.count, 2, "Expected two widget rows: \(combined)")
    for rowText in rows {
      let age = try XCTUnwrap(relativeAge(in: rowText), "Missing relative age: \(combined)")
      XCTAssertLessThanOrEqual(Double(age), limit, "Stale \(family) widget: \(combined)")
    }
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = "widget-\(family)-\(mode)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func relativeAge(in text: String) -> Int? {
    let minutesPattern = #"(?:(\d+)\s*m(?:in(?:ute)?s?)?\.?\s*(?:,\s*|and\s+)?)?"#
    let secondsPattern = #"(?:(\d+)\s*s(?:ec(?:ond)?s?)?\.?\s*)?"#
    guard let pattern = try? Regex(#"\W*"# + minutesPattern + secondsPattern + #"ago\W*"#),
      let match = text.wholeMatch(of: pattern),
      match[1].substring != nil || match[2].substring != nil,
      let minutes = Int(match[1].substring ?? "0"), minutes <= 5,
      let seconds = Int(match[2].substring ?? "0"), seconds < 60
    else { return nil }
    return minutes * 60 + seconds
  }

  @MainActor
  private func widget(on springboard: XCUIApplication, row: String) -> XCUIElement {
    springboard.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Feed started", row)
    ).firstMatch
  }

  @MainActor
  private func emptyWidget(on springboard: XCUIApplication) -> XCUIElement {
    let predicate = NSPredicate(
      format: "label CONTAINS %@ OR label CONTAINS %@", "No entries yet.", "Unavailable")
    return springboard.descendants(matching: .any).matching(predicate).firstMatch
  }

  @MainActor
  private func label(_ name: String, on springboard: XCUIApplication) -> XCUIElement {
    let pattern = "\\s*\(NSRegularExpression.escapedPattern(for: name))\\s*"
    return springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label MATCHES %@", pattern)).firstMatch
  }

  @MainActor
  private func tapGalleryResult(on springboard: XCUIApplication, family: String) throws {
    let result = springboard.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Changelog", "Care times")
    )
    _ = result.firstMatch.waitForExistence(timeout: 10)
    let visible = result.allElementsBoundByIndex.first(where: \.isHittable) ?? result.firstMatch
    try requireVisible(
      visible, "Changelog / Care times gallery result", on: springboard, family: family, wait: false
    )
    visible.tap()
  }

  @MainActor
  private func openMenu(
    _ name: String, revealing destination: XCUIElement, step: String,
    on springboard: XCUIApplication, family: String
  ) throws {
    let trigger = label(name, on: springboard)
    _ = trigger.wait(for: \.isHittable, toEqual: true, timeout: 10)
    try requireVisible(trigger, name, on: springboard, family: family, wait: false)
    settle()
    for _ in 0..<3 {
      if destination.exists { break }
      guard trigger.exists, trigger.isHittable else { break }
      trigger.tap()
      if destination.waitForExistence(timeout: 5) { break }
    }
    try requireVisible(destination, step, on: springboard, family: family, wait: false)
  }

  @MainActor
  private func tap(_ name: String, on springboard: XCUIApplication, family: String) throws {
    let element = label(name, on: springboard)
    try requireVisible(element, name, on: springboard, family: family)
    element.tap()
  }

  @MainActor
  private func requireVisible(
    _ element: XCUIElement, _ step: String, on springboard: XCUIApplication, family: String,
    wait: Bool = true
  ) throws {
    let exists = wait ? element.waitForExistence(timeout: 10) : element.exists
    guard exists, element.isHittable else {
      let message = "Could not place \(family): \(step)\n\(springboard.debugDescription)"
      XCTFail(message)
      throw CocoaError(.featureUnsupported)
    }
  }
}
