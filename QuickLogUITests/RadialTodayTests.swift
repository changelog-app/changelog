import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testRadialQuickLogLight() throws {
    try exerciseRadialNursing(.light)
    try captureRadialRings(.light)
  }

  @MainActor
  func testRadialQuickLogNight() throws {
    try exerciseRadialNursing(.night)
    try captureRadialRings(.night)
  }

  @MainActor
  func testRadialBottleTapAndDrag() throws {
    let app = try launchRadialFixture(.light, clock: true)
    let bottle = app.buttons["logBottle"]
    let saveBottle = app.buttons["saveBottle"]
    let banner = app.staticTexts["radialSavedBanner"]
    dragRadial(bottle, in: app, radius: 16)
    XCTAssertFalse(saveBottle.exists)
    XCTAssertFalse(banner.exists)
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    XCTAssertTrue(app.staticTexts["No entries yet."].waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.tabBars.buttons["Today"])

    dragRadial(bottle, in: app, radius: 120, degrees: -19)
    XCTAssertTrue(banner.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(banner.label.hasPrefix("Bottle saved"))
    let detail = NSPredicate(format: "label BEGINSWITH %@", "90 mL at 11:45")
    XCTAssertTrue(app.staticTexts.matching(detail).firstMatch.exists)
    XCTAssertFalse(saveBottle.exists)
    tapWhenEnabled(bottle)
    XCTAssertTrue(saveBottle.waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.buttons["Cancel"])
    XCTAssertTrue(saveBottle.waitForNonExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let rows = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Bottle"))
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(rows.firstMatch.label.hasPrefix("Bottle, 90 milliliters"))
    XCTAssertEqual(rows.count, 1)
  }

  @MainActor
  private func exerciseRadialNursing(_ palette: Palette) throws {
    let app = try launchRadialFixture(palette, clock: true)
    let banner = app.staticTexts["radialSavedBanner"]
    dragRadial(app.buttons["logNursing"], in: app, radius: 120, degrees: 16)
    waitForLabel(banner, "Feed started", in: app)
    let stop = app.buttons["stopNursing"]
    dragRadial(stop, in: app, radius: 16)
    XCTAssertTrue(stop.exists, "Releasing inside the hub must not activate Stop")
    dragRadial(stop, in: app, radius: 66)
    let receipt = app.staticTexts.matching(identifier: "radialSavedBanner")
      .matching(NSPredicate(format: "label == %@", "Feed saved")).firstMatch
    XCTAssertTrue(
      receipt.waitForExistence(timeout: Self.busyTimeout), "Stop did not show a radial receipt")
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let rows = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Nursing"))
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: Self.busyTimeout))
    let label = rows.firstMatch.label
    XCTAssertTrue(
      label.hasPrefix("Nursing, both, 15 min"), "Expected a backdated stop, got \(label)")
    XCTAssertEqual(rows.count, 1)
  }

  @MainActor
  func testStopNursingTapAfterRadialCancel() throws {
    let app = try launchRadialFixture(.light, clock: false)
    let start = app.buttons["logNursing"]
    let stop = app.buttons["stopNursing"]
    let running = element("runningFeed", in: app)
    choose(app.buttons["Left"], from: start)
    waitForLabel(running, "Nursing, left side", in: app)
    dragRadial(stop, in: app, radius: 16)
    XCTAssertTrue(stop.exists)
    XCTAssertTrue(running.exists)
    XCTAssertFalse(app.staticTexts["radialSavedBanner"].exists)
    tapWhenEnabled(stop)
    assertSaved("Feed saved", in: app)
    XCTAssertTrue(stop.waitForNonExistence(timeout: Self.busyTimeout))

    choose(app.buttons["Right"], from: start)
    waitForLabel(running, "Nursing, right side", in: app)
    tapWhenEnabled(stop)
    assertSaved("Feed saved", in: app)
    XCTAssertTrue(stop.waitForNonExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    assertSavedRow("timelineRow", prefix: "Nursing, left", in: app)
    assertSavedRow("timelineRow", prefix: "Nursing, right", in: app)
  }

  @MainActor
  private func launchRadialFixture(
    _ palette: Palette, clock: Bool, preview: Bool = false
  ) throws -> XCUIApplication {
    try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-bottleVolumeUnit", "milliliters",
      ] + (clock ? ["-qaNow", "2026-12-15T12:00", "-qaRadialClock", "YES"] : [])
        + (preview ? ["-qaRadialPreview", "YES"] : []))
  }

  @MainActor
  private func captureRadialRings(_ palette: Palette) throws {
    let app = try launchRadialFixture(palette, clock: true, preview: true)
    dragRadial(app.buttons["logBottle"], in: app, radius: 16)
    let bottle = radialScreenshot(app, slot: "Bottle", named: "radial-bottle-\(palette.rawValue)")
    dragRadial(app.buttons["logNursing"], in: app, radius: 120, degrees: 16)
    dragRadial(app.buttons["stopNursing"], in: app, radius: 16)
    let stop = radialScreenshot(
      app, slot: "Stop nursing", named: "radial-stop-nursing-\(palette.rawValue)")
    [bottle, stop].forEach(add)
  }

  @MainActor
  private func dragRadial(
    _ button: XCUIElement, in app: XCUIApplication, radius: CGFloat, degrees: CGFloat = 0
  ) {
    XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: Self.busyTimeout))
    XCTAssertTrue(settled(button))
    XCTAssertTrue(button.isHittable)
    pressAndDragRadial(button, in: app, radius: radius, degrees: degrees)
  }

  @MainActor
  private func radialScreenshot(
    _ app: XCUIApplication, slot: String, named name: String
  ) -> XCTAttachment {
    waitForLabel(element("qaRadialRing", in: app), slot, in: app)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    return shot
  }
}
