import XCTest

/// The pictures of #985: a pump's time is its start. On the live clock, as the edit drawer checks times against it.
extension QuickLogScreenshotTests {
  @MainActor
  func testPumpStart() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaInAppTimersOnly",
      ] + Self.english)
    try capturePumpDrawer(in: app)
    try capturePumpEdit(in: app)
    try capturePumpOverlap(in: app)
  }

  @MainActor
  private func capturePumpDrawer(in app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["logPump"])
    let started = element("whenStepper", in: app)
    XCTAssertTrue(started.waitForExistence(timeout: Self.busyTimeout))
    expectStart("15 minutes ago", in: app)
    try shoot(app, named: "pump-start-drawer-light")
    tapWhenEnabled(app.buttons["increaseDuration"])
    expectStart("10 minutes ago", in: app)
    try shoot(app, named: "pump-start-length-light")
    tapWhenEnabled(app.buttons["whenLater"])
    XCTAssertTrue(app.buttons["savePump"].wait(for: \.isEnabled, toEqual: false, timeout: 10))
    try shoot(app, named: "pump-start-future-light")
    tapWhenEnabled(app.buttons["whenEarlier"])
    tapWhenEnabled(app.buttons["savePump"])
    XCTAssertTrue(app.buttons["savePump"].waitForNonExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(app.buttons["bannerEdit"].waitForExistence(timeout: Self.busyTimeout))
  }

  @MainActor
  private func capturePumpEdit(in app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["bannerEdit"])
    XCTAssertTrue(app.buttons["startedLater"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "pump-start-edit-light")
    tapWhenEnabled(app.buttons["startedLater"])
    let reason = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH \"A pump can't end in the future.\""))
    XCTAssertTrue(reason.firstMatch.waitForExistence(timeout: 10))
    try shoot(app, named: "pump-start-edit-future-light")
    tapWhenEnabled(app.buttons["startedEarlier"])
    XCTAssertTrue(reason.firstMatch.waitForNonExistence(timeout: 10))
    tapWhenEnabled(app.buttons["entryDone"])
    XCTAssertTrue(app.buttons["entryDone"].waitForNonExistence(timeout: Self.busyTimeout))
  }

  /// The next pump counts back into the one just logged, in the drawer and on the ring.
  @MainActor
  private func capturePumpOverlap(in app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["logPump"])
    let reason = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH 'Overlaps the pump that started'"))
    XCTAssertTrue(reason.firstMatch.waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "pump-start-overlap-light")
    for _ in 0..<3 { tapWhenEnabled(app.buttons["whenEarlier"]) }
    tapWhenEnabled(app.buttons["savePump"])
    XCTAssertTrue(app.buttons["savePump"].waitForNonExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(app.buttons["bannerEdit"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "pump-start-message-light")

    app.terminate()
    app.launchArguments += ["-qaRadialPreview", "YES", "-qaRadialTimePreview", "YES"]
    app.launch()
    let pump = app.buttons["logPump"]
    XCTAssertTrue(pump.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(settled(pump, enabled: true))
    pressAndDragRadial(pump, in: app, radius: 16, degrees: 0)
    XCTAssertTrue(element("qaRadialRing", in: app).waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "pump-start-ring-light")
  }

  @MainActor
  private func expectStart(_ text: String, in app: XCUIApplication) {
    let value = NSPredicate(format: "value BEGINSWITH %@", text)
    let started = app.buttons.matching(identifier: "whenStepper").matching(value).firstMatch
    XCTAssertTrue(started.waitForExistence(timeout: 10), "The start is not \(text)")
  }
}
