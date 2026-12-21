import UIKit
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
    _ palette: Palette, clock: Bool, preview: Bool = false, journal: UUID = UUID(),
    now: String = "2026-12-15T12:00"
  ) throws -> XCUIApplication {
    try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", journal.uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-bottleVolumeUnit", "milliliters",
      ] + (clock ? ["-qaNow", now, "-qaRadialClock", "YES"] : [])
        + (preview
          ? [
            "-qaRadialPreview", "YES",
            "-UIPreferredContentSizeCategoryName",
            UIContentSizeCategory.extraExtraExtraLarge.rawValue,
          ] : []))
  }

  @MainActor
  private func captureRadialRings(_ palette: Palette) throws {
    let journal = UUID()
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
    let start = formatter.string(from: Date.now - 35 * 60)
    let app = try launchRadialFixture(
      palette, clock: true, preview: true, journal: journal, now: start)
    for (id, slot) in [
      ("logBottle", "Bottle"), ("logDiaper", "Diaper"),
      ("logNursing", "Nursing"), ("logPump", "Pump"),
    ] {
      captureRadialRing(id, slot: slot, palette: palette, in: app)
    }
    choose(app.buttons["Left"], from: app.buttons["logNursing"])
    choose(app.buttons["Start pumping"], from: app.buttons["logPump"])
    XCTAssertTrue(
      app.buttons["stopPumping"].wait(for: \.isEnabled, toEqual: true, timeout: Self.busyTimeout))

    // Resume on the real clock so elapsed digits and the stop ring agree.
    app.terminate()
    let running = try launchRadialFixture(palette, clock: false, preview: true, journal: journal)
    captureRadialRing("stopNursing", slot: "Stop nursing", palette: palette, in: running)
    captureRadialRing("stopPumping", slot: "Stop pumping", palette: palette, in: running)
  }

  @MainActor
  private func captureRadialRing(
    _ id: String, slot: String, palette: Palette, in app: XCUIApplication
  ) {
    let button = app.buttons[id]
    XCTAssertTrue(button.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(settled(button))
    let label = button.label
    let frame = button.frame
    dragRadial(button, in: app, radius: 16)
    waitForLabel(element("qaRadialRing", in: app), slot, in: app)
    XCTAssertEqual(button.label, label)
    XCTAssertEqual(button.frame, frame)
    XCTAssertFalse(app.staticTexts["radialSavedBanner"].exists)
    let slug = slot.lowercased().replacingOccurrences(of: " ", with: "-")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "radial-\(slug)-\(palette.rawValue)"
    shot.lifetime = .keepAlways
    add(shot)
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
}
