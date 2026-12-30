import XCTest

/// Only a real hold shows it: letting go inside the ring logs something, a drag logs twice or at the wrong time, or
/// Stop no longer reacts to a tap after a hold.
extension QuickLogScreenshotTests {
  @MainActor
  func testRadialHold() throws {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "-qaNow", "2026-12-15T12:00", "-qaRadialClock", "YES",
      ] + Self.english)
    let bottle = app.buttons["logBottle"]
    XCTAssertTrue(bottle.waitForExistence(timeout: Self.busyTimeout))
    holdAndDrag(bottle, in: app, radius: 16)
    XCTAssertFalse(app.buttons["saveBottle"].exists, "A cancelled hold opened the drawer")
    assertEmptyLog(in: app)

    // Straight up: the middle amount in the inner ring, 15 minutes ago in the outer one.
    holdAndDrag(bottle, in: app, radius: 120)
    XCTAssertTrue(app.staticTexts["savedBanner"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(app.buttons["saveBottle"].exists)
    waitForBannerToClear(app)

    holdAndDrag(app.buttons["logNursing"], in: app, radius: 120)
    let feed = element("runningFeed", in: app)
    XCTAssertTrue(feed.waitForExistence(timeout: Self.busyTimeout))
    waitForBannerToClear(app)
    let stop = app.buttons["stopNursing"]
    holdAndDrag(stop, in: app, radius: 16)
    XCTAssertTrue(stop.exists && feed.exists, "A cancelled hold stopped the feed")
    stopNursing(in: app)
    waitForBannerToClear(app)

    app.showEntries()
    assertOneRow("Nursing", in: app)
    let nursing = timelineRow("Nursing", in: app).label
    XCTAssertTrue(nursing.contains("15 min"), "Expected a start 15 minutes ago, got \(nursing)")
    assertOneRow("90 milliliters", in: app)
    let time = timelineRow("90 milliliters", in: app).value as? String ?? ""
    XCTAssertTrue(time.contains("11:45"), time)
    try captureRing(app)
  }

  /// XCTest returns after the finger lifts, so a preview keeps the ring on screen.
  @MainActor
  private func captureRing(_ app: XCUIApplication) throws {
    app.terminate()
    app.launchArguments += ["-qaRadialPreview", "YES", "-qaRadialTimePreview", "YES"]
    app.launch()
    holdAndDrag(app.buttons["logBottle"], in: app, radius: 16)
    XCTAssertTrue(element("qaRadialRing", in: app).waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "radial-bottle-large-light")
  }

  @MainActor
  private func holdAndDrag(_ button: XCUIElement, in app: XCUIApplication, radius: CGFloat) {
    XCTAssertTrue(settled(button, enabled: true))
    XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
    pressAndDragRadial(button, in: app, radius: radius, degrees: 0)
  }
}
