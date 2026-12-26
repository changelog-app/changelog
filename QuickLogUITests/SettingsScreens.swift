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
  func testSettingsStaysOpenDuringDynamicTypeAudit() throws {
    let app = try launchOnFreshSimulator(
      .light,
      arguments: [
        "-qaJournal", UUID().uuidString, "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue,
      ])
    tapWhenEnabled(app.buttons["settings"])
    let settings = app.navigationBars["Settings"]
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    setTextSize("accessibility1")  // Ignored without -qaTestDynamicType.
    XCTAssertTrue(sizeProbe("large", in: app).waitForExistence(timeout: 10))
    XCTAssertTrue(settings.exists)

    var findings: [String] = []
    do {
      try app.performAccessibilityAudit(for: .dynamicType) { issue in
        findings.append(issue.compactDescription)
        return true
      }
    } catch {
      findings.append("Audit error: \(error)")
    }
    if !findings.isEmpty {
      let attachment = XCTAttachment(string: findings.joined(separator: "\n"))
      attachment.name = "Settings Dynamic Type audit"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    XCTAssertTrue(settings.waitForExistence(timeout: 5), "Settings closed during the audit")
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
    if palette == .light {
      for stale in ["on", "automatic"] {
        try checkOvernightSettings(stale)
      }
    }
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-nextFeedIntervalMinutes", "0", "-AppleLocale", "en_US",
        "-qaCustomizeSuite", UUID().uuidString, "-nightPalette", "on",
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
      relaunchAtAX5(app)
      XCTAssertTrue(gear.waitForExistence(timeout: 10))
      gear.tap()
      try captureSettingsSheet(in: app, named: "settings-ax5", palette: .light)
      try captureAbout(in: app, named: "settings-about-ax5", palette: .light)
      app.buttons["settingsDone"].tap()
      try captureEstimateSettings(in: app, named: "settings-estimate-off-tap-ax5")
    }
    app.terminate()
    try captureAutomatic(palette, state: "learning", time: "5:41 PM")
    try captureAutomatic(palette, state: "learned", time: "5:11 PM")
    try captureEstimateDetails(palette)
    try captureEraseWarning(palette)
    let ounces = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCustomizeSuite", UUID().uuidString,
        "-AppleLocale", "en_US", "-bottleVolumeUnit", "fluidOunces",
      ])
    tapWhenEnabled(ounces.buttons["settings"])
    add(try captureBottleShortcuts(ounces, palette, unit: "fl oz", stem: "floz"))
  }

  @MainActor
  private func captureEraseWarning(_ palette: Palette) throws {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "--fake-account-signed-in",
        "--fake-account-erase-unconfirmed", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ])
    defer { app.terminate() }
    for size in palette == .light ? ["light", "ax5"] : ["dark"] {
      if size == "ax5" { relaunchAtAX5(app) }
      tapWhenEnabled(app.buttons["settings"])
      let scroll = app.scrollViews["settingsScroll"]
      let erase = app.buttons["erase-phone"]
      XCTAssertTrue(scroll.waitForExistence(timeout: Self.busyTimeout))
      for _ in 0..<14 where !erase.isHittable { drag(scroll, from: 0.8, to: 0.3) }
      tapWhenEnabled(erase)
      // iOS exposes the confirmation as nested buttons with the same identifier.
      let buttons = app.sheets["Erase this iPhone?"].buttons
      let confirm = buttons.matching(identifier: "confirm-erase-phone").firstMatch
      tapWhenEnabled(
        confirm.waitForExistence(timeout: 1)
          ? confirm : buttons.matching(identifier: "Erase this iPhone").firstMatch)
      let warning = element("erase-phone-result", in: app)
      XCTAssertTrue(warning.waitForExistence(timeout: Self.busyTimeout))
      XCTAssertEqual(
        warning.label,
        """
        Erased from this iPhone. Couldn't confirm this iPhone was removed from the shared log. \
        The log's owner can remove you in Settings > Caregivers. That stops sync on all your iPhones. \
        If you own the log, end sharing from another iPhone signed in as you. That stops sync for everyone.
        """)
      for _ in 0..<6 where warning.frame.minY > scroll.frame.midY {
        drag(scroll, from: 0.65, to: 0.4)
      }
      XCTAssertTrue(warning.isHittable)
      add(try capture(app, scroll: scroll, named: "settings-erase-\(size)", palette: palette))
    }
  }

  @MainActor
  private func checkOvernightSettings(_ stale: String) throws {
    let app = try launchOnFreshSimulator(
      .light,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T03:00", "-nightPalette", stale,
      ], useJournalHour: true)
    defer { app.terminate() }
    tapWhenEnabled(app.buttons["settings"])
    let scroll = app.scrollViews["settingsScroll"]
    XCTAssertTrue(scroll.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(element("nightPalette", in: app).exists)
    _ = try capture(app, scroll: scroll, named: "3 AM with stale \(stale)", palette: .dark)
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
    XCTAssertTrue(page.waitForExistence(timeout: Self.busyTimeout))
    let ring = app.switches["timeRingEnabled"]
    XCTAssertTrue(ring.exists)
    let detail = try capture(
      app, scroll: app.scrollViews.firstMatch, named: "settings-time-shortcuts-\(mode)",
      palette: palette)
    let first = app.buttons["timeShortcut1"]
    tapWhenEnabled(ring)
    XCTAssertTrue(first.wait(for: \.isEnabled, toEqual: false, timeout: Self.busyTimeout))
    tapWhenEnabled(ring)
    let customItem = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier == %@ OR label == %@", "customTimeShortcut", "Custom…")
    ).firstMatch
    choose(customItem, from: first)
    XCTAssertTrue(
      app.navigationBars["Custom time shortcut"].waitForExistence(timeout: Self.busyTimeout))
    let sheet = app.scrollViews.containing(.textField, identifier: "Minutes").firstMatch
    XCTAssertEqual(sheet.textFields["Minutes"].value as? String, "5")
    let custom = try capture(
      app, scroll: sheet, named: "settings-custom-time-\(mode)", palette: palette)
    tapWhenEnabled(app.navigationBars["Custom time shortcut"].buttons["Cancel"])
    tapWhenEnabled(page.buttons.firstMatch)
    return [overview, amounts, detail, custom]
  }

  @MainActor
  private func captureAutomatic(_ palette: Palette, state: String, time: String) throws {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T14:41",
        "-qaEstimateFixture", state, "-AppleLocale", "en_US",
        "-nextFeedEstimateMode", "automatic", "-nextFeedIntervalMinutes", "180",
        "-nextFeedLastFixedMinutes", "180",
      ])
    defer { app.terminate() }
    let card = element("nextFeedEstimate", in: app)
    XCTAssertTrue(card.waitForExistence(timeout: Self.busyTimeout))
    let spoken = card.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    XCTAssertTrue(spoken.contains("around \(time)"), spoken)
    let note =
      state == "learned" ? "Based on recent feeds." : "Using 3 hours as a fallback."
    XCTAssertTrue(spoken.contains(note), spoken)
    let today = app.scrollViews.firstMatch
    for _ in 0..<4 where card.frame.maxY > dockTop(app) || !card.isHittable {
      drag(today, from: 0.5, to: 0.25)
    }
    XCTAssertTrue(card.isHittable && card.frame.maxY <= dockTop(app))
    let name = "estimate-\(palette.rawValue)"
    add(try capture(app, scroll: today, named: "\(name)-\(state)", palette: palette))
    guard state == "learning" else { return }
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
