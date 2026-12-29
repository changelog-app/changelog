import XCTest

extension XCTestCase {
  @MainActor
  func assertBuiltCameraPrompt(in probe: XCUIElement) {
    guard probe.waitForExistence(timeout: 10), let value = probe.value as? String else {
      return XCTFail("Built camera prompt probe missing")
    }
    let prompt = value.components(separatedBy: ";").first { $0.hasPrefix("camera=") }
    let description = prompt.map { String($0.dropFirst("camera=".count)) }
    let activity = "Built NSCameraUsageDescription: \(description ?? "missing")"
    XCTContext.runActivity(named: activity) { _ in
      XCTAssertEqual(description, "Scan your partner’s invite code to join their log.")
    }
  }

  enum Palette { case light, dark }

  @MainActor
  func launchOnFreshSimulator(
    estimateEnabled: Bool = false, arguments: [String] = []
  ) throws -> XCUIApplication {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["FRESH_QUICK_LOG_SIMULATOR"] == "1",
      "Capture only on a fresh synthetic simulator."
    )
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-qaAppearanceHour", "12"] + arguments
    if !arguments.contains("-bottleVolumeUnit") {
      app.launchArguments += ["-bottleVolumeUnit", "milliliters"]
    }
    if estimateEnabled {
      app.launchArguments += ["-nextFeedEstimateMode", "fixed", "-nextFeedIntervalMinutes", "150"]
    }
    XCUIDevice.shared.appearance = .light
    app.launch()
    return app
  }

  @MainActor
  func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: id).firstMatch
  }

  // Busy runners answered one UI query in 4–15 s (#409 run 50329175926), so 10 s waits polled once.
  static let busyTimeout: TimeInterval = 30

  /// A tap can land before a sheet settles and the field never takes focus (#496 run 50653324884:
  /// "Neither element nor any descendant has keyboard focus"). Tap until it has focus, then type.
  @MainActor
  func typeFocused(_ text: String, into field: XCUIElement) {
    let focused = NSPredicate(format: "hasKeyboardFocus == true")
    for _ in 0..<3 {
      field.tap()
      let wait = XCTNSPredicateExpectation(predicate: focused, object: field)
      if XCTWaiter.wait(for: [wait], timeout: 5) == .completed { break }
    }
    field.typeText(text)
  }

  /// A tap on an enabled, settled menu button can still leave its menu shut (full run 50679067605:
  /// `logPump`, then no menu item for 30 s; the button's hold recognizer runs first and may take
  /// it). Tap again until the item shows, then tap the item.
  @MainActor
  func choose(_ item: XCUIElement, from trigger: XCUIElement) {
    for _ in 0..<3 {
      if item.exists { break }
      tapWhenEnabled(trigger)
      if item.waitForExistence(timeout: 5) { break }
    }
    tapWhenEnabled(item)
  }

  @MainActor
  func logDiaper(_ kind: String, in app: XCUIApplication) {
    openDrawer(from: app.buttons["logDiaper"], until: app.buttons["saveDiaper"])
    app.saveDiaper(kind)
  }

  @MainActor
  func startNursing(_ side: String?, in app: XCUIApplication) {
    openDrawer(from: app.buttons["logNursing"], until: app.buttons["startNursing"])
    app.startNursing(side)
  }

  @MainActor
  private func openDrawer(from button: XCUIElement, until save: XCUIElement) {
    for _ in 0..<3 where !save.exists {
      tapWhenEnabled(button)
      if save.waitForExistence(timeout: 10) { break }
    }
  }

  /// Today disables its controls while a write or reload runs; a tap on a disabled control is dropped.
  @MainActor
  func tapWhenEnabled(
    _ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(
      settled(control, enabled: true), "\(control.identifier) never came to rest, enabled",
      file: file, line: line)
    XCTAssertTrue(
      control.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout),
      "\(control.identifier) not hittable", file: file, line: line)
    control.tap()
  }

  /// Menus morph in from their button. A hittability query mid-morph fails the test with "Activation point
  /// invalid" ("Left" in the side menu: 3 first attempts in 24 h, #428 run 50480788287). Wait for a still frame.
  @MainActor
  func settled(_ control: XCUIElement, enabled: Bool = false) -> Bool {
    var last: CGRect?
    let deadline = Date.now.addingTimeInterval(Self.busyTimeout)
    repeat {
      // One snapshot holds the frame and the state; each property read is a query of its own.
      let now = try? control.snapshot()
      let frame = now.flatMap { $0.frame.isEmpty || enabled && !$0.isEnabled ? nil : $0.frame }
      if let frame, frame == last { return true }
      last = frame
      _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Frame settles")], timeout: 0.2)
    } while Date.now < deadline
    return false
  }

  /// Fails with the label actually shown and a screenshot, so a missed tap stays visible.
  @MainActor
  func waitForLabel(
    _ element: XCUIElement, _ expected: String, in app: XCUIApplication, context: String = "",
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard !element.wait(for: \.label, toEqual: expected, timeout: Self.busyTimeout) else { return }
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "label-miss"
    shot.lifetime = .keepAlways
    add(shot)
    XCTFail(
      "Expected \"\(expected)\", saw \"\(element.label)\" \(context)", file: file, line: line)
  }

  /// Replaces what the sheet filled in.
  @MainActor
  func enterAmount(
    _ text: String, in app: XCUIApplication, field id: String = "bottleAmount"
  ) {
    tapWhenEnabled(element("amountValue", in: app))
    let field = app.textFields[id]
    XCTAssertTrue(field.waitForExistence(timeout: 10), "Amount field did not open")
    let old = (field.value as? String ?? "").count
    typeFocused(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old) + text, into: field)
    tapWhenEnabled(app.buttons["Done"])
  }

  @MainActor
  func waitForBannerToClear(
    _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(
      app.staticTexts["savedBanner"].waitForNonExistence(timeout: Self.busyTimeout),
      "Saved banner stayed", file: file, line: line)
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
    // Each save shows its rows before it confirms; controls stay disabled until then
    // (#499 run 50665782862: a plain logDiaper tap in that window was dropped). Every seed tap waits for enabled.
    tapWhenEnabled(bottle)
    let formula = app.buttons["Formula"]
    XCTAssertTrue(formula.waitForExistence(timeout: 10), "Bottle sheet did not finish loading")
    if !formula.isSelected { formula.tap() }
    enterAmount("120", in: app)
    let saveBottle = app.buttons["saveBottle"]
    XCTAssertTrue(saveBottle.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    saveBottle.tap()
    XCTAssertTrue(saveBottle.waitForNonExistence(timeout: 10), "Bottle sheet did not dismiss")
    assertSavedRow(
      "lastFeed", prefix: "Last feed, Logged just now, Bottle, 120 milliliters, formula", in: app)

    let stop = app.buttons["stopNursing"]
    let start = app.buttons["logNursing"]
    XCTAssertTrue(start.waitForExistence(timeout: 10))
    startNursing("Left", in: app)
    XCTAssertTrue(stop.waitForExistence(timeout: Self.busyTimeout))
    let feed = element("runningFeed", in: app)
    waitForLabel(feed, "Nursing, left side", in: app)
    tapWhenEnabled(app.buttons["switchSide"])
    waitForLabel(feed, "Nursing, right side", in: app)

    logDiaper("Wet", in: app)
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
