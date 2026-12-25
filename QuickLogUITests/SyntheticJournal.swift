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

  enum Palette: String {
    case light, dark
  }

  @MainActor
  func launchOnFreshSimulator(
    _ palette: Palette, estimateEnabled: Bool = false, arguments: [String] = [],
    gate: String = "FRESH_QUICK_LOG_SIMULATOR", useJournalHour: Bool = false
  ) throws -> XCUIApplication {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment[gate] == "1",
      "Capture only on a fresh synthetic simulator."
    )
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = (useJournalHour ? [] : ["-qaAppearanceHour", "12"]) + arguments
    if gate == "FRESH_QUICK_LOG_SIMULATOR", !arguments.contains("-bottleVolumeUnit") {
      app.launchArguments += ["-bottleVolumeUnit", "milliliters"]
    }
    if estimateEnabled {
      app.launchArguments += ["-nextFeedEstimateMode", "fixed", "-nextFeedIntervalMinutes", "150"]
    }
    XCUIDevice.shared.appearance = palette == .dark ? .dark : .light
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
  /// `logPump`, then no "Start pumping" for 30 s; the button's hold recognizer runs first and may take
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

  /// Today disables its controls while a write or reload runs; a tap on a disabled control is dropped.
  @MainActor
  func tapWhenEnabled(
    _ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(
      control.wait(for: \.isEnabled, toEqual: true, timeout: Self.busyTimeout),
      "\(control.identifier) stayed disabled", file: file, line: line)
    XCTAssertTrue(
      settled(control), "\(control.identifier) never came to rest on screen", file: file,
      line: line)
    XCTAssertTrue(
      control.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout),
      "\(control.identifier) not hittable", file: file, line: line)
    control.tap()
  }

  /// Menus morph in from their button. A hittability query mid-morph fails the test with "Activation point
  /// invalid" ("Left" in the side menu: 3 first attempts in 24 h, #428 run 50480788287). Wait for a still frame.
  @MainActor
  func settled(_ control: XCUIElement) -> Bool {
    var last = CGRect.null
    let deadline = Date.now.addingTimeInterval(Self.busyTimeout)
    while Date.now < deadline {
      let frame = control.frame
      if !frame.isEmpty, frame == last { return true }
      last = frame
      _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Frame settles")], timeout: 0.3)
    }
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
  func seedJournal(_ app: XCUIApplication, onSave: ((String, String) -> Void)? = nil) {
    let bottle = app.buttons["logBottle"]
    XCTAssertTrue(bottle.waitForExistence(timeout: 10))
    // A previous capture attempt might have stopped inside the concurrent-timer test.
    // Each save shows its rows before it confirms; controls stay disabled until then
    // (#499 run 50665782862: a plain logDiaper tap in that window was dropped, Wet never
    // appeared). Every seed tap waits for enabled.
    if app.buttons["stopPumping"].exists {
      tapWhenEnabled(app.buttons["stopPumping"])
      app.buttons["skipPumpAmount"].tap()
    }
    tapWhenEnabled(bottle)
    let formula = app.buttons["Formula"]
    XCTAssertTrue(formula.waitForExistence(timeout: 10), "Bottle sheet did not finish loading")
    if !formula.isSelected { formula.tap() }
    app.buttons["amountChip120"].tap()
    let saveBottle = app.buttons["saveBottle"]
    XCTAssertTrue(saveBottle.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    saveBottle.tap()
    onSave?("bottle", "Bottle saved")
    XCTAssertTrue(saveBottle.waitForNonExistence(timeout: 10), "Bottle sheet did not dismiss")

    // Appearance runs and Xcode retries share the disposable synthetic journal.
    let stop = app.buttons["stopNursing"]
    if stop.exists { tapWhenEnabled(stop) }
    let start = app.buttons["logNursing"]
    XCTAssertTrue(start.waitForExistence(timeout: 10))
    choose(app.buttons["Left"], from: start)
    XCTAssertTrue(stop.waitForExistence(timeout: Self.busyTimeout))
    let feed = element("runningFeed", in: app)
    waitForLabel(feed, "Nursing, left side", in: app)
    tapWhenEnabled(app.buttons["switchSide"])
    waitForLabel(feed, "Nursing, right side", in: app)
    assertSavedRow("lastBottle", prefix: "Bottle, 120 milliliters, formula", in: app)

    choose(app.buttons["Wet"], from: app.buttons["logDiaper"])
    onSave?("wet-diaper", "Wet diaper saved")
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
