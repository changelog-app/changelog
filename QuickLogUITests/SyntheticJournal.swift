import XCTest

extension XCTestCase {
  enum Palette: String {
    case light, dark, night
  }

  @MainActor
  func launchOnFreshSimulator(
    _ palette: Palette, estimateEnabled: Bool = false, arguments: [String] = [],
    gate: String = "FRESH_QUICK_LOG_SIMULATOR"
  ) throws -> XCUIApplication {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment[gate] == "1",
      "Capture only on a fresh synthetic simulator."
    )
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-nightPalette", palette == .night ? "on" : "off"] + arguments
    if estimateEnabled { app.launchArguments += ["-nextFeedIntervalMinutes", "150"] }
    XCUIDevice.shared.appearance = palette == .dark ? .dark : .light
    app.launch()
    return app
  }

  @MainActor
  func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: id).firstMatch
  }

  @MainActor
  func assertSaved(_ title: String, in app: XCUIApplication) {
    let banner = app.staticTexts.matching(identifier: "savedBanner")
      .matching(NSPredicate(format: "label == %@", title)).firstMatch
    XCTAssertTrue(banner.waitForExistence(timeout: 10), title)
  }

  @MainActor
  func assertSavedRow(_ id: String, prefix: String, in app: XCUIApplication) {
    let row = app.descendants(matching: .any).matching(identifier: id)
      .matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10), "Missing saved row: \(prefix)")
  }

  @MainActor
  func seedJournal(_ app: XCUIApplication) {
    let bottle = app.buttons["logBottle"]
    XCTAssertTrue(bottle.waitForExistence(timeout: 10))
    // A previous capture attempt might have stopped inside the concurrent-timer test.
    if app.buttons["stopPumping"].exists {
      app.buttons["stopPumping"].tap()
      app.buttons["skipPumpAmount"].tap()
    }
    XCTAssertTrue(bottle.wait(for: \.isHittable, toEqual: true, timeout: 10))
    bottle.tap()
    let formula = app.buttons["Formula"]
    XCTAssertTrue(formula.waitForExistence(timeout: 10), "Bottle sheet did not finish loading")
    if !formula.isSelected { formula.tap() }
    app.buttons["amountChip120"].tap()
    let saveBottle = app.buttons["saveBottle"]
    XCTAssertTrue(saveBottle.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    saveBottle.tap()
    XCTAssertTrue(saveBottle.waitForNonExistence(timeout: 10), "Bottle sheet did not dismiss")

    // Appearance runs and Xcode retries share the disposable synthetic journal.
    let stop = app.buttons["stopNursing"]
    if stop.exists { stop.tap() }
    let start = app.buttons["logNursing"]
    XCTAssertTrue(start.waitForExistence(timeout: 10))
    start.tap()
    app.buttons["Left"].tap()
    XCTAssertTrue(stop.waitForExistence(timeout: 10))
    let feed = element("runningFeed", in: app)
    XCTAssertEqual(feed.label, "Nursing, left side")
    let switchSide = app.buttons["switchSide"]
    switchSide.tap()
    let switched = NSPredicate(format: "label == %@", "Nursing, right side")
    expectation(for: switched, evaluatedWith: feed)
    waitForExpectations(timeout: 10)
    assertSavedRow("lastBottle", prefix: "Bottle, 120 milliliters, formula", in: app)

    app.buttons["logDiaper"].tap()
    let wet = app.buttons["Wet"]
    XCTAssertTrue(wet.wait(for: \.isHittable, toEqual: true, timeout: 10))
    wet.tap()
    assertSavedRow("lastDiaper", prefix: "Diaper, wet", in: app)
  }

  @MainActor
  func drag(_ scroll: XCUIElement, from startY: CGFloat, to endY: CGFloat) {
    let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startY))
    let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: endY))
    // Hold at the end of the drag to prevent momentum before measuring or capturing.
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
  }
}
