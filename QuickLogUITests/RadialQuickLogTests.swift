import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testRadialQuickLogLight() throws {
    try exerciseRadialQuickLog(.light)
  }

  @MainActor
  func testRadialQuickLogNight() throws {
    try exerciseRadialQuickLog(.night)
  }

  @MainActor
  private func exerciseRadialQuickLog(_ palette: Palette) throws {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "-qaNow", "2026-12-15T12:00", "-qaRadialClock", "YES", "-qaCaptureRadialRing", "YES",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-bottleVolumeUnit", "milliliters",
      ])
    let bottle = app.buttons["logBottle"]
    let saveBottle = app.buttons["saveBottle"]
    tapWhenEnabled(bottle)
    XCTAssertTrue(saveBottle.waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.buttons["Cancel"])
    XCTAssertTrue(saveBottle.waitForNonExistence(timeout: Self.busyTimeout))

    let banner = app.staticTexts["radialSavedBanner"]
    dragRadial(bottle, in: app, radius: 16)
    XCTAssertFalse(saveBottle.exists)
    XCTAssertFalse(banner.exists)
    let bottleRing = radialScreenshot(
      app, slot: "Bottle", named: "radial-bottle-\(palette.rawValue)")

    dragRadial(bottle, in: app, radius: 120, degrees: -19)
    XCTAssertTrue(banner.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(banner.label.hasPrefix("Bottle saved"))
    let detail = NSPredicate(format: "label BEGINSWITH %@", "90 mL at 11:45")
    XCTAssertTrue(app.staticTexts.matching(detail).firstMatch.exists)
    XCTAssertFalse(saveBottle.exists)

    dragRadial(app.buttons["logNursing"], in: app, radius: 120, degrees: 16)
    waitForLabel(banner, "Feed started", in: app)
    let stop = app.buttons["stopNursing"]
    dragRadial(stop, in: app, radius: 16)
    XCTAssertTrue(stop.exists)
    XCTAssertFalse(banner.exists && banner.label == "Feed saved")
    let stopRing = radialScreenshot(
      app, slot: "Stop nursing", named: "radial-stop-nursing-\(palette.rawValue)")

    dragRadial(stop, in: app, radius: 66)
    waitForLabel(banner, "Feed saved", in: app)
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let rows = app.buttons.matching(identifier: "timelineRow")
    let nursingRow = rows.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Nursing, both, 15 min"))
    let bottleRow = rows.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Bottle, 90 milliliters"))
    XCTAssertTrue(nursingRow.firstMatch.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(bottleRow.firstMatch.exists)
    XCTAssertEqual(rows.matching(NSPredicate(format: "label BEGINSWITH %@", "Bottle")).count, 1)
    XCTAssertEqual(rows.matching(NSPredicate(format: "label BEGINSWITH %@", "Nursing")).count, 1)
    [bottleRing, stopRing].forEach(add)
  }

  @MainActor
  private func dragRadial(
    _ button: XCUIElement, in app: XCUIApplication, radius: CGFloat, degrees: CGFloat = 0
  ) {
    XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: Self.busyTimeout))
    XCTAssertTrue(settled(button))
    XCTAssertTrue(button.isHittable)
    // Aim from an inset touch-down point so a docked half-row can open vertically.
    let screen = app.frame
    let frame = button.frame
    let touchX = min(max(screen.midX, frame.minX + 24), frame.maxX - 24)
    let start = button.coordinate(
      withNormalizedOffset: CGVector(dx: (touchX - frame.minX) / frame.width, dy: 0.5))
    let angle = degrees * .pi / 180
    let direction: CGFloat = frame.midY < screen.midY ? 1 : -1
    let offset = CGVector(dx: radius * sin(angle), dy: radius * cos(angle) * direction)
    start.press(forDuration: 0.5, thenDragTo: start.withOffset(offset))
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
