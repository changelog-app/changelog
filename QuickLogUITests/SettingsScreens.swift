import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func captureSettings(_ palette: Palette) throws {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-nextFeedIntervalMinutes", "0", "-AppleLocale", "en_US",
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
    try captureSettingsAbout(in: app, named: "settings-about-\(palette.rawValue)", palette: palette)
    if palette == .light {
      app.buttons["settingsDone"].tap()
      try captureEstimateSettings(in: app, named: "settings-estimate-off-tap")
      relaunchAtAX5(app)
      XCTAssertTrue(gear.waitForExistence(timeout: 10))
      gear.tap()
      try captureSettingsSheet(in: app, named: "settings-ax5", palette: .light)
      try captureSettingsAbout(in: app, named: "settings-about-ax5", palette: .light)
      app.buttons["settingsDone"].tap()
      try captureEstimateSettings(in: app, named: "settings-estimate-off-tap-ax5")
    }
    app.terminate()
    if palette != .dark {
      try captureAutomatic(palette, state: "learning", time: "5:41 PM")
      try captureAutomatic(palette, state: "learned", time: "5:11 PM")
    }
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
      state == "learned" ? "Based on recent feeds." : "Using 3 h until there are enough feeds."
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
    if focusEstimate {
      XCTAssertTrue(app.switches["estimateEnabled"].isHittable)
    } else {
      XCTAssertTrue(app.buttons["settingsAccount"].isHittable)
      XCTAssertTrue(app.buttons["settingsCaregivers"].exists)
    }
    add(try capture(app, scroll: scroll, named: name, palette: palette))
  }

  @MainActor
  private func captureSettingsAbout(in app: XCUIApplication, named name: String, palette: Palette)
    throws
  {
    let scroll = app.scrollViews["settingsScroll"]
    let copy = app.buttons["copyDiagnostics"]
    for _ in 0..<12 where !scroll.frame.contains(copy.frame) || !copy.isHittable {
      scroll.swipeUp()
    }
    XCTAssertTrue(copy.isHittable)
    XCTAssertEqual(element("diagnosticsAccount", in: app).label, "Account")
    XCTAssertEqual(element("diagnosticsSync", in: app).value as? String, "Off")
    add(try capture(app, scroll: scroll, named: name, palette: palette))
  }
}
