import UIKit
import XCTest
import notify

extension QuickLogScreenshotTests {
  @MainActor
  func testSheetsStayOpenAcrossDynamicTypeBoundary() throws {
    let app = try launchOnFreshSimulator(
      .light,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaTestDynamicType", "YES",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-bottleVolumeUnit", "milliliters",
      ])
    XCTAssertTrue(sizeProbe("large", in: app).waitForExistence(timeout: 10))
    try checkTodaySheetsAcrossDynamicType(in: app)
    try checkJournalSheetsAcrossDynamicType(in: app)
  }

  @MainActor
  private func checkTodaySheetsAcrossDynamicType(in app: XCUIApplication) throws {
    tapWhenEnabled(app.buttons["settings"])
    let settings = app.navigationBars["Settings"]
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    let caregiversLink = app.buttons["settingsCaregivers"]
    for _ in 0..<4 where !caregiversLink.isHittable { app.scrollViews["settingsScroll"].swipeUp() }
    tapWhenEnabled(caregiversLink)
    let caregivers = app.navigationBars["Caregivers"]
    try acrossSizeBoundary(in: app, retaining: caregivers)
    tapWhenEnabled(caregivers.buttons.firstMatch)
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    tapWhenEnabled(app.buttons["settingsDone"])

    tapWhenEnabled(app.buttons["logBottle"])
    let clear = app.buttons["Clear amount"]
    if clear.exists { clear.tap() }
    let amount = element("amountValue", in: app)
    tapWhenEnabled(amount)
    let field = app.textFields["bottleAmount"]
    tapWhenEnabled(field)
    field.typeText("75")
    tapWhenEnabled(app.buttons["Done"])
    XCTAssertEqual(amount.value as? String, "75 milliliters")
    try acrossSizeBoundary(in: app, retaining: app.navigationBars["Bottle"]) {
      XCTAssertEqual(amount.value as? String, "75 milliliters")
    }
    tapWhenEnabled(app.buttons["Cancel"])
  }

  @MainActor
  private func checkJournalSheetsAcrossDynamicType(in app: XCUIApplication) throws {
    choose(app.buttons["Wet"], from: app.buttons["logDiaper"])
    assertSavedRow("lastDiaper", prefix: "Diaper, wet", in: app)
    choose(app.buttons["Left"], from: app.buttons["logNursing"])
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: 10))
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let diaper = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Diaper, wet")).firstMatch
    tapWhenEnabled(diaper)
    try acrossSizeBoundary(in: app, retaining: app.navigationBars["Edit entry"])
    tapWhenEnabled(app.buttons["Cancel"])

    tapWhenEnabled(app.tabBars.buttons["Growth"])
    tapWhenEnabled(app.buttons["addMeasurement"])
    try acrossSizeBoundary(in: app, retaining: app.navigationBars["Add measurement"])
    tapWhenEnabled(app.buttons["Cancel"])

    let tray = element("pinnedTray", in: app)
    let stop = app.buttons.matching(identifier: "stopNursing")
    try acrossSizeBoundary(in: app, retaining: app.navigationBars["Growth"]) {
      XCTAssertEqual(stop.count, 1, "Expected one running-feed control")
      if sizeProbe("accessibility1", in: app).exists {
        XCTAssertTrue(tray.exists)
        XCTAssertTrue(tray.frame.contains(stop.firstMatch.frame))
        let gap = app.tabBars.firstMatch.frame.minY - tray.frame.maxY
        XCTAssertLessThan(gap, 44, "Unexpected space for a second accessory")
      } else {
        XCTAssertFalse(tray.exists, "Standard text size should use the native accessory")
        XCTAssertFalse(stop.firstMatch.frame.isEmpty)
      }
    }
  }

  @MainActor
  private func acrossSizeBoundary(
    in app: XCUIApplication, retaining element: XCUIElement, check: () -> Void = {}
  ) throws {
    XCTAssertTrue(element.waitForExistence(timeout: 10))
    for size in ["accessibility1", "large"] {
      setTextSize(size)
      XCTAssertTrue(sizeProbe(size, in: app).waitForExistence(timeout: 10), "Expected \(size)")
      XCTAssertTrue(element.waitForExistence(timeout: 5), "\(element) closed at \(size)")
      check()
    }
  }

  /// In the running app: `XCUIApplication.open(_:)` relaunches it and closes every sheet (run 50566378877).
  private func setTextSize(_ size: String) {
    notify_post("com.kivarsha.changelog.qa-text-size.\(size)")
  }

  @MainActor
  private func sizeProbe(_ size: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: "qaProbe")
      .matching(NSPredicate(format: "value CONTAINS %@", "size=\(size);")).firstMatch
  }
}

extension QuickLogScreenshotTests {
  @MainActor
  func captureSettings(_ palette: Palette) throws {
    try captureOunceShortcuts(palette)
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-nextFeedIntervalMinutes", "0", "-AppleLocale", "en_US",
        "-qaCustomizeSuite", UUID().uuidString, "-nightPalette", "on", "-qaCaptureCustomTime",
      ])
    let gear = app.buttons["settings"]
    XCTAssertTrue(gear.waitForExistence(timeout: 10))
    XCTAssertEqual(gear.label, "Settings")
    XCTAssertFalse(element("versionFooter", in: app).exists)

    if palette == .light {
      add(
        try capture(
          app, scroll: app.scrollViews.firstMatch, named: "settings-gear", palette: .light))
    }

    gear.tap()
    try captureSettingsSheet(in: app, named: "settings-\(palette.rawValue)", palette: palette)
    try customize(app, palette).forEach(add)
    try captureAbout(in: app, named: "settings-about-\(palette.rawValue)", palette: palette)
    if palette == .light {
      app.buttons["settingsDone"].tap()
      try captureEstimateSettings(in: app, named: "settings-estimate-off-tap")
    }
    app.terminate()
    try captureEraseWarning(palette, interrupted: false)
    try captureEraseWarning(palette, interrupted: true)
  }
  @MainActor
  private func captureEraseWarning(_ palette: Palette, interrupted: Bool) throws {
    let failure = "--fake-account-cleanup-failure"
    let scenario =
      interrupted
      ? ["--fake-account-signed-out", "--fake-account-erase-interrupted", failure]
      : ["--fake-account-signed-in", "--fake-account-erase-unconfirmed"]
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ] + scenario)
    defer { app.terminate() }
    if interrupted {
      choose(app.buttons["Wet"], from: app.buttons["logDiaper"])
      assertSavedRow("lastDiaper", prefix: "Diaper, wet", in: app)
    }
    tapWhenEnabled(openEraseSection(in: app))
    confirmErase(in: app)
    let warning = element("erase-phone-result", in: app)
    XCTAssertTrue(warning.waitForExistence(timeout: Self.busyTimeout))
    if interrupted {
      app.terminate()
      app.launchArguments.removeAll { $0 == failure }
      app.launch()
      _ = openEraseSection(in: app)
      XCTAssertTrue(warning.waitForExistence(timeout: Self.busyTimeout))
    }
    let expected =
      interrupted
      ? "Couldn't finish erasing this iPhone. Try again."
      : """
      Erased from this iPhone. Couldn't confirm this iPhone was removed from the shared log. \
      The log's owner can remove you in Settings > Caregivers. That stops sync on all your iPhones. \
      If you own the log, end sharing from another iPhone signed in as you. That stops sync for everyone.
      """
    XCTAssertEqual(warning.label, expected)
    let scroll = app.scrollViews["settingsScroll"]
    for _ in 0..<6 where warning.frame.minY > scroll.frame.midY {
      drag(scroll, from: 0.65, to: 0.4)
    }
    XCTAssertTrue(warning.isHittable)
    let state = interrupted ? "erase-interrupted" : "erase"
    add(
      try capture(
        app, scroll: scroll, named: "settings-\(state)-\(palette.rawValue)", palette: palette))
  }

  @MainActor
  private func openEraseSection(in app: XCUIApplication) -> XCUIElement {
    tapWhenEnabled(app.buttons["settings"])
    let scroll = app.scrollViews["settingsScroll"]
    let erase = app.buttons["erase-phone"]
    XCTAssertTrue(scroll.waitForExistence(timeout: Self.busyTimeout))
    for _ in 0..<14 where !erase.isHittable { drag(scroll, from: 0.8, to: 0.3) }
    return erase
  }

  @MainActor
  private func confirmErase(in app: XCUIApplication) {
    // iOS exposes the confirmation as nested buttons with the same identifier.
    let buttons = app.sheets["Erase this iPhone?"].buttons
    let confirm = buttons.matching(identifier: "confirm-erase-phone").firstMatch
    tapWhenEnabled(
      confirm.waitForExistence(timeout: 1)
        ? confirm : buttons.matching(identifier: "Erase this iPhone").firstMatch)
  }

  @MainActor
  private func customize(_ app: XCUIApplication, _ palette: Palette) throws -> [XCTAttachment] {
    let settings = app.scrollViews["settingsScroll"]
    let shortcuts = app.buttons["settingsTimeShortcuts"]
    let bottle = app.buttons["settingsBottleShortcuts"]
    for _ in 0..<5 where !settings.frame.contains(bottle.frame) || !bottle.isHittable {
      drag(settings, from: 0.65, to: 0.45)
    }
    XCTAssertTrue(settings.frame.contains(bottle.frame) && bottle.isHittable)
    XCTAssertEqual(bottle.value as? String, "Based on last bottle")
    XCTAssertTrue(app.buttons["settingsLogButtons"].isHittable)
    XCTAssertEqual(shortcuts.value as? String, "5 minutes, 15 minutes, 30 minutes ago. Ring on.")
    let mode = palette.rawValue
    let overview = try capture(
      app, scroll: settings, named: "settings-customize-\(mode)", palette: palette)
    let amounts = try captureBottleShortcuts(app, palette, unit: "mL", stem: "ml")
    tapWhenEnabled(shortcuts)
    let page = app.navigationBars["Time shortcuts"]
    let custom = try captureCustomTime(app, palette)
    XCTAssertTrue(page.wait(for: \.isHittable, toEqual: true, timeout: Self.busyTimeout))
    XCTAssertTrue(app.switches["timeRingEnabled"].exists)
    let detail = try capture(
      app, scroll: app.scrollViews.firstMatch, named: "settings-time-shortcuts-\(mode)",
      palette: palette)
    tapWhenEnabled(page.buttons.firstMatch)
    return [overview, amounts, detail, custom]
  }

  @MainActor
  private func captureCustomTime(
    _ app: XCUIApplication, _ palette: Palette
  ) throws -> XCTAttachment {
    let navigation = app.navigationBars["Custom time shortcut"]
    XCTAssertTrue(navigation.waitForExistence(timeout: Self.busyTimeout))
    let sheet = app.scrollViews.containing(.textField, identifier: "Minutes").firstMatch
    XCTAssertEqual(sheet.textFields["Minutes"].value as? String, "5")
    let custom = try capture(
      app, scroll: sheet, named: "settings-custom-time-\(palette.rawValue)", palette: palette)
    tapWhenEnabled(navigation.buttons["Cancel"])
    return custom
  }

  @MainActor
  func captureAutomatic(_ palette: Palette) throws {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T14:41",
        "-qaEstimateFixture", "learning", "-AppleLocale", "en_US",
        "-nextFeedEstimateMode", "automatic", "-nextFeedIntervalMinutes", "180",
        "-nextFeedLastFixedMinutes", "180",
      ])
    defer { app.terminate() }
    let card = element("nextFeedEstimate", in: app)
    XCTAssertTrue(card.waitForExistence(timeout: Self.busyTimeout))
    let spoken = card.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    XCTAssertTrue(spoken.contains("around 5:41 PM"), spoken)
    XCTAssertTrue(spoken.contains("Using 3 hours as a fallback."), spoken)
    let today = app.scrollViews.firstMatch
    for _ in 0..<4 where card.frame.maxY > dockTop(app) || !card.isHittable {
      drag(today, from: 0.5, to: 0.25)
    }
    XCTAssertTrue(card.isHittable && card.frame.maxY <= dockTop(app))
    let name = "estimate-\(palette.rawValue)"
    add(try capture(app, scroll: today, named: "\(name)-learning", palette: palette))
    tapWhenEnabled(app.buttons["settings"])
    let settings = app.scrollViews["settingsScroll"]
    let interval = app.buttons["feedInterval"]
    XCTAssertTrue(interval.waitForExistence(timeout: Self.busyTimeout))
    for _ in 0..<4 where !interval.isHittable { drag(settings, from: 0.6, to: 0.45) }
    XCTAssertTrue(interval.isHittable)
    XCTAssertEqual(
      interval.value as? String,
      "Automatic. Estimates the next feed from the last 48 hours of feed logs.")
    add(try capture(app, scroll: settings, named: "\(name)-settings", palette: palette))
  }

  @MainActor
  private func captureEstimateSettings(in app: XCUIApplication, named name: String) throws {
    let estimate = app.buttons["nextFeedEstimate"]
    XCTAssertTrue(estimate.waitForExistence(timeout: 10))
    XCTAssertTrue(estimate.label.contains("Next feed estimate is off"))
    XCTAssertTrue(estimate.label.contains("Turn it on in Settings."))
    let today = app.scrollViews.firstMatch
    for _ in 0..<4 where !estimate.isHittable { drag(today, from: 0.45, to: 0.25) }
    XCTAssertTrue(estimate.isHittable)
    XCTAssertGreaterThanOrEqual(estimate.frame.height, 44)
    estimate.tap()
    try captureSettingsSheet(in: app, named: name, palette: .light, focusEstimate: true)
  }

  @MainActor
  private func captureSettingsSheet(
    in app: XCUIApplication, named name: String, palette: Palette, focusEstimate: Bool = false
  ) throws {
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
    let scroll = app.scrollViews["settingsScroll"]
    XCTAssertTrue(scroll.waitForExistence(timeout: 10))
    XCTAssertFalse(element("nightPalette", in: app).exists)
    if focusEstimate {
      XCTAssertTrue(app.switches["estimateEnabled"].isHittable)
    } else {
      XCTAssertTrue(app.buttons["settingsAccount"].isHittable)
      let caregivers = app.buttons.matching(identifier: "settingsCaregivers")
        .matching(NSPredicate(format: "value == %@", "This iPhone only"))
      XCTAssertTrue(caregivers.firstMatch.waitForExistence(timeout: 10))
    }
    add(try capture(app, scroll: scroll, named: name, palette: palette))
  }

  @MainActor
  private func captureAbout(in app: XCUIApplication, named name: String, palette: Palette) throws {
    let scroll = app.scrollViews["settingsScroll"]
    let copy = app.buttons["copyDiagnostics"]
    for _ in 0..<12 where !scroll.frame.contains(copy.frame) || !copy.isHittable {
      scroll.swipeUp()
    }
    XCTAssertTrue(copy.isHittable)
    XCTAssertEqual(element("diagnosticsAccount", in: app).label, "Account")
    XCTAssertFalse(element("diagnosticsSync", in: app).exists)
    add(try capture(app, scroll: scroll, named: name, palette: palette))
  }
}
