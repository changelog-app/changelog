import UIKit
import XCTest

final class QuickLogScreenshotTests: XCTestCase {
  @MainActor
  func testSyntheticQuickLog() throws {
    var confirmations: [XCTAttachment] = []
    let app = try launchWithSyntheticJournal(.light) { confirmations.append($0) }
    let standard = try baselineMeasurements(app)
    let light = try captureJournal(app, named: "quick-log-light", palette: .light)
    exerciseCorrections(app)
    let entriesLight = try captureEntries(app, mode: "light", palette: .light)

    relaunchAtAX5(app)
    let accessibility = try captureLightAX(app, baseline: standard)

    app.terminate()
    app.launchArguments.removeLast(2)
    app.launch()
    let lightEstimate = try captureEstimate(
      app, named: "quick-log-light-\(light.count + 1)", palette: .light)
    app.terminate()
    app.launchArguments.removeLast(4)
    app.launch()
    let timers = try exerciseConcurrentTimers(app, mode: "light", palette: .light)
    var shots = confirmations + light + [lightEstimate] + entriesLight
    shots += accessibility + timers
    shots += try capturePractice(app, mode: "light", palette: .light)
    shots += try capturePractice(app, mode: "ax", palette: .light)
    shots.append(try captureFailedSave(.light))
    try captureSettings(.light)
    shots += try captureAccount(.light)
    shots += try captureAccount(.light, accessibility: true)
    shots.append(try captureDayLineNearHour(.light))
    shots.append(try captureDayLineNearHour(.light, ax5: true))
    shots += try captureLogSheets(.light)
    shots += try captureLogSheets(.light, ax5: true)
    // Failed attempts must not leave named screenshots that collide with the retry.
    shots.forEach(add)
  }

  @MainActor
  private func captureLightAX(
    _ app: XCUIApplication, baseline: (feedHeight: CGFloat, buttonWidth: CGFloat)
  ) throws -> [XCTAttachment] {
    let feed = element("runningFeed", in: app)
    XCTAssertTrue(feed.waitForExistence(timeout: 10))
    XCTAssertGreaterThan(feed.frame.height, baseline.feedHeight)
    let stop = app.buttons["stopNursing"]
    assertPinned(app, "stopNursing", "switchSide")
    let axNursing = try capture(
      app, scroll: app.scrollViews.firstMatch, named: "quick-log-ax-nursing", palette: .light,
      pinnedTray: true)
    XCTAssertGreaterThan(app.buttons["logBottle"].frame.width, baseline.buttonWidth)
    let accessibility = try captureJournal(
      app, named: "quick-log-ax", palette: .light, diaperKind: "dirty", pinnedControl: stop)
    let entriesAX = try captureEntries(app, mode: "ax", palette: .light)
    logMixedDiaper(app)
    // At AX5 the save banner occupies a row above Pump. Its dismissal moves the tap target.
    XCTAssertTrue(app.staticTexts["savedBanner"].waitForNonExistence(timeout: 10))
    startAXPump(app)
    try assertTodayBottom(app, rows: ["lastBottle", "lastDiaper"], showsEstimate: false)
    let axBoth = try capture(
      app, scroll: app.scrollViews.firstMatch, named: "quick-log-ax-both-bottom", palette: .light)
    try assertAXSwitchLabels(app, palette: .light)
    stopAXPump(app)
    let axEstimate = try captureEstimate(
      app, named: "quick-log-ax-\(accessibility.count + 1)", palette: .light, accessibility: true)
    return accessibility + [axEstimate, axNursing, axBoth] + entriesAX
  }

  @MainActor
  private func baselineMeasurements(_ app: XCUIApplication) throws -> (
    feedHeight: CGFloat, buttonWidth: CGFloat
  ) {
    let snapshot = try app.snapshot()
    let feed = try XCTUnwrap(snapshotNode(snapshot) { $0.identifier == "runningFeed" })
    let bottle = try XCTUnwrap(snapshotNode(snapshot) { $0.identifier == "logBottle" })
    return (feed.frame.height, bottle.frame.width)
  }

  @MainActor
  func testSyntheticQuickLogDark() throws {
    let app = try launchWithSyntheticJournal(.dark)
    try checkDarkAXTray(app)
    let pages = try captureJournal(app, named: "quick-log-dark", palette: .dark)
    let entries = try captureEntries(app, mode: "dark", palette: .dark)
    let estimate = try captureEstimate(
      app, named: "quick-log-dark-\(pages.count + 1)", palette: .dark)
    app.terminate()
    app.launch()
    let timers = try exerciseConcurrentTimers(app, mode: "dark", palette: .dark)
    let practice = try capturePractice(app, mode: "dark", palette: .dark)
    try captureSettings(.dark)
    let account = try captureAccount(.dark)
    (pages + [estimate] + entries + timers + practice + account).forEach(add)
  }

  @MainActor
  func testSyntheticQuickLogNight() throws {
    var confirmations: [XCTAttachment] = []
    let app = try launchWithSyntheticJournal(.night) { confirmations.append($0) }
    let pages = try captureJournal(app, named: "quick-log-night", palette: .night)
    try assertNightTab("Timeline", in: app)
    app.tabBars.buttons["Timeline"].tap()
    try assertNightTab("Today", in: app)
    app.tabBars.buttons["Today"].tap()
    let entries = try captureEntries(app, mode: "night", palette: .night)
    let estimate = try captureEstimate(
      app, named: "quick-log-night-\(pages.count + 1)", palette: .night)
    app.terminate()
    app.launch()
    let timers = try exerciseConcurrentTimers(app, mode: "night", palette: .night)
    let practice = try capturePractice(app, mode: "night", palette: .night)
    let failedSave = try captureFailedSave(.night)
    try captureSettings(.night)
    let account = try captureAccount(.night)
    let dayLine = try captureDayLineNearHour(.night)
    let shots = confirmations + pages + [estimate] + entries + timers + practice
    let sheets = try captureLogSheets(.night)
    (shots + [failedSave, dayLine] + account + sheets).forEach(add)
  }

  @MainActor
  func testSyntheticQuickLogNightAX() throws {
    try captureNightAX()
    try captureLogSheets(.night, ax5: true).forEach(add)
  }

  @MainActor
  func testTimelineNoteCanBeEditedAndRemoved() throws {
    // Kept banners: each save's banner stays until the next save replaces it, so slow simulators
    // cannot miss the 4 s window (flake sweep 2026-12-17).
    let app = try launchOnFreshSimulator(
      .light, arguments: ["-syntheticJournal", "-syntheticKeepSavedBanner"])
    exerciseTimelineNote(app)
  }

  @MainActor
  func testMeasurementSaveRejectsFiniteInputOutsideBaseUnitRange() throws {
    let app = try launchOnFreshSimulator(
      .light,
      arguments: [
        "-syntheticJournal", "-syntheticKeepSavedBanner", "-AppleLanguages", "(en)",
        "-AppleLocale", "en_US",
      ])
    app.tabBars.buttons["Growth"].tap()
    app.buttons["addMeasurement"].tap()
    app.segmentedControls["measurementUnits"].buttons["Imperial"].tap()
    let head = app.textFields["measurementHead"]
    head.tap()
    // 10^308 inches is finite, but its centimeter conversion overflows.
    head.typeText("1" + String(repeating: "0", count: 308))
    let warning = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Measurement is out of range.")).firstMatch
    XCTAssertTrue(warning.waitForExistence(timeout: 10))
    let save = app.buttons["entrySave"]
    XCTAssertFalse(save.isEnabled)

    head.typeText(XCUIKeyboardKey.delete.rawValue)
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    XCTAssertTrue(warning.waitForNonExistence(timeout: 5))
    save.tap()
    assertSaved("Measurement saved", in: app)
  }

  @MainActor
  func testSyntheticQuickLogIncreasedContrast() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["QUICK_LOG_INCREASED_CONTRAST"] == "1",
      "Run with simulator Increase Contrast enabled."
    )
    // Publish the batch only after all captures succeed so XCTest retries do not duplicate evidence.
    let light = try captureIncreasedContrastEstimate(
      .light, named: "quick-log-contrast-light-1", rgb: 0x62513C)
    let night = try captureIncreasedContrastEstimate(
      .night, named: "quick-log-contrast-night-1", rgb: 0xB47C45)
    let accounts = try [Palette.light, .dark, .night].flatMap {
      try captureIncreasedContrastDelete($0)
    }
    ([light, night] + accounts).forEach(add)
  }

  @MainActor
  func testBottleSheetHidesWhileInactive() throws {
    let app = try launchOnFreshSimulator(.light)
    let bottle = app.buttons["logBottle"]
    XCTAssertTrue(bottle.waitForExistence(timeout: 10))
    bottle.tap()
    let clear = app.buttons["Clear amount"]
    if clear.exists { clear.tap() }
    element("amountValue", in: app).tap()
    let amount = app.textFields["bottleAmount"]
    amount.tap()
    amount.typeText("75")
    let save = app.buttons["saveBottle"]
    let title = app.navigationBars["Bottle"]
    XCTAssertEqual(amount.value as? String, "75")
    XCTAssertTrue(save.exists)
    XCTAssertTrue(title.exists)

    // Pull down Control Center from the right edge of the status bar. iOS 27.2 backgrounds the app under
    // Notification Center after the shard's earlier tests (state 3 in runs 50057802771, 50148218472);
    // Control Center keeps it inactive in the foreground there (50148218472).
    let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0))
    let down = app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.6))
    top.press(forDuration: 0.1, thenDragTo: down)
    XCTAssertTrue(amount.waitForNonExistence(timeout: 10))
    XCTAssertEqual(app.state, .runningForeground)
    XCTAssertTrue(app.windows.firstMatch.exists)
    XCTAssertFalse(save.exists)
    XCTAssertFalse(title.exists)

    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
    let swipeEnd = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
    bottom.press(forDuration: 0.1, thenDragTo: swipeEnd)
    XCTAssertTrue(amount.waitForExistence(timeout: 10))
    XCTAssertEqual(amount.value as? String, "75")

    XCUIDevice.shared.press(.home)
    app.activate()
    XCTAssertTrue(amount.waitForExistence(timeout: 10))
    XCTAssertEqual(amount.value as? String, "75")
  }

  @MainActor
  func launchWithSyntheticJournal(
    _ palette: Palette, onConfirmation: ((XCTAttachment) -> Void)? = nil
  ) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      palette, estimateEnabled: true, arguments: ["-qaInAppTimersOnly"])
    // Appearance runs and retries can reuse the journal; only a fresh journal has no feeds.
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: 10))
    if app.staticTexts["Nothing here yet. Your first entry starts the day."].exists {
      XCTAssertEqual(
        element("nextFeedEstimate", in: app).label, "Next feed estimate: after the first feed")
    }
    seedJournal(app) { name, title in
      guard let onConfirmation else { return }
      self.assertSaved(title, in: app)
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "quick-log-\(palette.rawValue)-\(name)-saved"
      shot.lifetime = .keepAlways
      onConfirmation(shot)
    }
    seedEntries(app)
    // Relaunch before capturing: the running session, switched side and records must survive.
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: 10))
    return app
  }
}

extension QuickLogScreenshotTests {
  @MainActor
  private func captureJournal(
    _ app: XCUIApplication, named name: String, palette: Palette, diaperKind: String = "wet",
    pinnedControl: XCUIElement? = nil
  ) throws -> [XCTAttachment] {
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.navigationBars["Today"].exists || app.navigationBars["Tonight"].exists)
    let feed = element("runningFeed", in: app)
    let tree = try app.snapshot()
    let runningFeed = try XCTUnwrap(snapshotNode(tree) { $0.identifier == "runningFeed" })
    XCTAssertEqual(runningFeed.label, "Nursing, right side")
    XCTAssertFalse((runningFeed.value as? String ?? "").isEmpty)
    XCTAssertNil(snapshotNode(tree) { $0.identifier == "nextFeedEstimate" })
    let bottle = element("lastBottle", in: app)
    let diaper = element("lastDiaper", in: app)

    let scroll = app.scrollViews.firstMatch
    let controls = ["logBottle", "stopNursing", "logDiaper", "logPump", "switchSide"].map {
      app.buttons[$0]
    }
    var remaining = [feed, bottle, diaper] + controls
    var attachments: [XCTAttachment] = []
    for page in 1...7 {
      attachments.append(
        try capture(app, scroll: scroll, named: "\(name)-\(page)", palette: palette))
      remaining.removeAll { element in
        guard element.exists else { return false }
        let frame = element.frame
        // A pinned dock sits outside the scrolling content. Check it against the window instead.
        let bounds =
          element.elementType == .button ? app.frame : scroll.frame.intersection(app.frame)
        guard !frame.isEmpty && bounds.contains(frame) && element.isHittable else { return false }
        if element.identifier == "lastBottle" {
          XCTAssertTrue(element.label.hasPrefix("Bottle, 120 milliliters, formula"))
        } else if element.identifier == "lastDiaper" {
          XCTAssertTrue(element.label.hasPrefix("Diaper, \(diaperKind)"))
        }
        return true
      }
      if remaining.isEmpty {
        return attachments
      }
      // Start inside the records, not on the pinned controls.
      let pinnedTop = pinnedControl?.frame.minY ?? dockTop(app)
      let visible = min(1, (pinnedTop - scroll.frame.minY) / scroll.frame.height)
      drag(scroll, from: 0.85 * visible, to: 0.20 * visible)
    }
    XCTFail("\(name) did not show: \(remaining.map(\.debugDescription))")
    return []
  }

  @MainActor
  private func logMixedDiaper(_ app: XCUIApplication) {
    let diaper = app.buttons["logDiaper"]
    let scroll = app.scrollViews.firstMatch
    for _ in 0..<8 where !diaper.isHittable {
      let above = diaper.frame.midY < scroll.frame.midY
      drag(scroll, from: above ? 0.25 : 0.55, to: above ? 0.55 : 0.25)
    }
    diaper.tap()
    XCTAssertTrue(app.buttons["Dirty"].exists)
    app.buttons["Mixed"].tap()
    assertSavedRow("lastDiaper", prefix: "Diaper, mixed", in: app)
  }

  @MainActor
  private func exerciseCorrections(_ app: XCUIApplication) {
    let tabs = app.tabBars.buttons
    let rows = app.buttons.matching(identifier: "timelineRow")
    tabs["Timeline"].tap()
    let wet = rows.matching(NSPredicate(format: "label == %@", "Diaper, wet")).firstMatch
    XCTAssertTrue(wet.waitForExistence(timeout: 10))
    wet.tap()
    app.buttons["entryDiaperKind"].tap()
    app.buttons["Dirty"].tap()
    let save = app.buttons["entrySave"]
    save.tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 10))
    let dirty = rows.matching(NSPredicate(format: "label == %@", "Diaper, dirty")).firstMatch
    XCTAssertTrue(dirty.waitForExistence(timeout: 10))
    tabs["Today"].tap()
    XCTAssertTrue(
      app.descendants(matching: .any).matching(identifier: "lastDiaper")
        .matching(NSPredicate(format: "label BEGINSWITH %@", "Diaper, dirty")).firstMatch
        .waitForExistence(timeout: 10))

    tabs["Timeline"].tap()
    let running = rows.firstMatch
    XCTAssertTrue(running.label.hasPrefix("Nursing"))
    running.tap()
    app.buttons["entryDelete"].tap()
    app.buttons["Remove from timeline"].tap()
    let undo = app.buttons["entryUndo"]
    XCTAssertTrue(undo.waitForExistence(timeout: 10))
    let stop = app.buttons["stopNursing"]
    XCTAssertTrue(stop.waitForNonExistence(timeout: 10))
    undo.tap()
    XCTAssertTrue(stop.waitForExistence(timeout: 10))
    XCTAssertTrue(rows.firstMatch.label.hasPrefix("Nursing"))
    tabs["Today"].tap()
    XCTAssertEqual(element("runningFeed", in: app).label, "Nursing, right side")
  }

  @MainActor
  func capture(
    _ app: XCUIApplication, scroll: XCUIElement, named name: String, palette: Palette,
    outline: (element: XCUIElement, rgb: UInt32)? = nil, pinnedTray: Bool = false
  ) throws -> XCTAttachment {
    if pinnedTray {
      XCTAssertTrue(element("pinnedTray", in: app).waitForExistence(timeout: 10), name)
    }
    let screenshot = app.screenshot()
    let image = try XCTUnwrap(screenshot.image.cgImage)
    if pinnedTray {
      try assertAXTray(app, image: image, palette: palette, named: name)
    }
    let window = app.frame
    let viewport = scroll.frame.intersection(window)
    let scaleX = CGFloat(image.width) / window.width
    let scaleY = CGFloat(image.height) / window.height
    // Sample the scroll view's gutter, including when a sheet is inset from the app window.
    let strip = CGRect(
      x: (viewport.minX - window.minX + 2) * scaleX, y: (viewport.midY - window.minY) * scaleY,
      width: 8 * scaleX, height: 8 * scaleY)
    let gutter = try XCTUnwrap(image.cropping(to: strip.integral))
    let red = try evidenceRGB(in: gutter)[0]
    switch palette {
    case .light: XCTAssertGreaterThan(red, 180, "\(name) missing light background (red \(red))")
    case .dark:
      XCTAssertTrue((12...60).contains(red), "\(name) missing dark background (red \(red))")
    case .night: XCTAssertLessThan(red, 8, "\(name) missing black night background (red \(red))")
    }
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    if let outline {
      try assertEstimateOutline(outline.element, scale: scaleX, rgb: outline.rgb, named: name)
    }
    return attachment
  }
}
