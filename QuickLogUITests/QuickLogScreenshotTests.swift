import UIKit
import XCTest

final class QuickLogScreenshotTests: XCTestCase {
  enum Palette: String {
    case light, dark, night
  }

  @MainActor
  func testSyntheticQuickLog() throws {
    let app = try launchWithSyntheticJournal(.light)
    let feed = element("runningFeed", in: app)
    let standardFeedHeight = feed.frame.height
    let standardButtonWidth = app.buttons["logBottle"].frame.width
    let light = try captureJournal(app, named: "quick-log-light", palette: .light)
    exerciseCorrections(app)
    let entriesLight = try captureEntries(app, mode: "light", palette: .light)

    app.terminate()
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName",
      UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
    ]
    app.launch()
    XCTAssertTrue(feed.waitForExistence(timeout: 10))
    XCTAssertGreaterThan(feed.frame.height, standardFeedHeight)
    let stop = app.buttons["stopNursing"]
    assertPinned(app, "stopNursing", "switchSide")
    let axNursing = try capture(
      app, scroll: app.scrollViews.firstMatch, named: "quick-log-ax-nursing", palette: .light)
    XCTAssertGreaterThan(app.buttons["logBottle"].frame.width, standardButtonWidth)
    let accessibility = try captureJournal(
      app, named: "quick-log-ax", palette: .light, diaperKind: "dirty", pinnedControl: stop)
    let entriesAX = try captureEntries(app, mode: "ax", palette: .light)
    logMixedDiaper(app)
    let axEstimate = try captureEstimate(
      app, named: "quick-log-ax-\(accessibility.count + 1)", palette: .light, accessibility: true)

    app.terminate()
    app.launchArguments.removeLast(2)
    app.launch()
    let lightEstimate = try captureEstimate(
      app, named: "quick-log-light-\(light.count + 1)", palette: .light)
    app.terminate()
    app.launchArguments.removeLast(2)
    app.launch()
    let estimate = element("nextFeedEstimate", in: app)
    XCTAssertTrue(estimate.waitForExistence(timeout: 10))
    XCTAssertTrue(estimate.label.hasPrefix("Next feed estimate is off"))
    XCTAssertTrue(estimate.label.contains("Settings › Apps › Changelog › Feed interval"))
    let timers = try exerciseConcurrentTimers(app, mode: "light", palette: .light)
    (light + [lightEstimate] + entriesLight).forEach(add)
    (accessibility + [axEstimate, axNursing] + entriesAX).forEach(add)
    timers.forEach(add)
    try capturePractice(app, mode: "light", palette: .light)
    try capturePractice(app, mode: "ax", palette: .light)
  }

  @MainActor
  func testSyntheticQuickLogDark() throws {
    let app = try launchWithSyntheticJournal(.dark)
    let pages = try captureJournal(app, named: "quick-log-dark", palette: .dark)
    let entries = try captureEntries(app, mode: "dark", palette: .dark)
    let estimate = try captureEstimate(
      app, named: "quick-log-dark-\(pages.count + 1)", palette: .dark)
    app.terminate()
    app.launch()
    let timers = try exerciseConcurrentTimers(app, mode: "dark", palette: .dark)
    (pages + [estimate] + entries + timers).forEach(add)
    try capturePractice(app, mode: "dark", palette: .dark)
  }

  @MainActor
  func testSyntheticQuickLogNight() throws {
    let app = try launchWithSyntheticJournal(.night)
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
    (pages + [estimate] + entries + timers).forEach(add)
    try capturePractice(app, mode: "night", palette: .night)
  }

  @MainActor
  func testSyntheticQuickLogNightAX() throws {
    try captureNightAX()
  }

  @MainActor
  func testTimelineNoteCanBeEditedAndRemoved() throws {
    let app = try launchOnFreshSimulator(.light)
    exerciseTimelineNote(app)
  }

  @MainActor
  func testSyntheticQuickLogIncreasedContrast() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["QUICK_LOG_INCREASED_CONTRAST"] == "1",
      "Run with simulator Increase Contrast enabled."
    )
    try captureIncreasedContrastEstimate(.light, named: "quick-log-contrast-light-1", rgb: 0x62513C)
    try captureIncreasedContrastEstimate(.night, named: "quick-log-contrast-night-1", rgb: 0xB47C45)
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

    // Pull down Notification Center from the left edge of the status bar.
    let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0))
    let down = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.9))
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
  func launchOnFreshSimulator(
    _ palette: Palette, estimateEnabled: Bool = false, arguments: [String] = []
  ) throws -> XCUIApplication {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["FRESH_QUICK_LOG_SIMULATOR"] == "1",
      "Capture only on a fresh synthetic simulator."
    )
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-nightPalette", palette == .night ? "on" : "off"] + arguments
    if estimateEnabled { app.launchArguments += ["-nextFeedIntervalMinutes", "150"] }
    XCUIDevice.shared.appearance = palette == .dark ? .dark : .light
    app.launch()
    return app
  }

  @MainActor
  func launchWithSyntheticJournal(_ palette: Palette) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(palette, estimateEnabled: true)
    // Appearance runs and retries can reuse the journal; only a fresh journal has no feeds.
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: 10))
    if app.staticTexts["Nothing here yet. Your first entry starts the day."].exists {
      XCTAssertEqual(
        element("nextFeedEstimate", in: app).label, "Next feed estimate: after the first feed")
    }
    seedJournal(app)
    seedEntries(app)
    // Relaunch before capturing: the running session, switched side and records must survive.
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: 10))
    return app
  }

  @MainActor
  func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: id).firstMatch
  }

  @MainActor
  func assertSaved(_ title: String, in app: XCUIApplication) {
    let banner = app.staticTexts.matching(identifier: "savedBanner")
      .matching(NSPredicate(format: "label == %@", title)).firstMatch
    XCTAssertTrue(banner.waitForExistence(timeout: 10), title)
  }

  @MainActor
  private func assertSavedRow(_ id: String, prefix: String, in app: XCUIApplication) {
    let row = app.descendants(matching: .any).matching(identifier: id)
      .matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10), "Missing saved row: \(prefix)")
  }

  @MainActor
  private func seedJournal(_ app: XCUIApplication) {
    let bottle = app.buttons["logBottle"]
    XCTAssertTrue(bottle.waitForExistence(timeout: 10))
    // A previous capture attempt might have stopped inside the concurrent-timer test.
    if app.buttons["stopPumping"].exists {
      app.buttons["stopPumping"].tap()
      app.buttons["skipPumpAmount"].tap()
    }
    XCTAssertTrue(bottle.wait(for: \.isHittable, toEqual: true, timeout: 10))
    bottle.tap()
    let formula = app.buttons["Formula"]
    XCTAssertTrue(formula.waitForExistence(timeout: 10), "Bottle sheet did not finish loading")
    if !formula.isSelected { formula.tap() }
    app.buttons["amountChip120"].tap()
    let saveBottle = app.buttons["saveBottle"]
    XCTAssertTrue(saveBottle.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    saveBottle.tap()
    XCTAssertTrue(saveBottle.waitForNonExistence(timeout: 10), "Bottle sheet did not dismiss")

    // Appearance runs and Xcode retries share the disposable synthetic journal.
    let stop = app.buttons["stopNursing"]
    if stop.exists { stop.tap() }
    let start = app.buttons["logNursing"]
    XCTAssertTrue(start.waitForExistence(timeout: 10))
    start.tap()
    app.buttons["Left"].tap()
    XCTAssertTrue(stop.waitForExistence(timeout: 10))
    let feed = element("runningFeed", in: app)
    XCTAssertEqual(feed.label, "Nursing, left side")
    let switchSide = app.buttons["switchSide"]
    switchSide.tap()
    let switched = NSPredicate(format: "label == %@", "Nursing, right side")
    expectation(for: switched, evaluatedWith: feed)
    waitForExpectations(timeout: 10)
    assertSavedRow("lastBottle", prefix: "Bottle, 120 milliliters, formula", in: app)

    app.buttons["logDiaper"].tap()
    app.buttons["Wet"].tap()
    assertSavedRow("lastDiaper", prefix: "Diaper, wet", in: app)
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
    XCTAssertEqual(feed.label, "Nursing, right side")
    XCTAssertFalse((feed.value as? String ?? "").isEmpty)
    XCTAssertFalse(element("nextFeedEstimate", in: app).exists)
    let bottle = element("lastBottle", in: app)
    let diaper = element("lastDiaper", in: app)

    let footer = element("versionFooter", in: app)
    let scroll = app.scrollViews.firstMatch
    let controls = ["logBottle", "stopNursing", "logDiaper", "logPump", "switchSide"].map {
      app.buttons[$0]
    }
    var remaining = [feed, bottle, diaper, footer] + controls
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
  func drag(_ scroll: XCUIElement, from startY: CGFloat, to endY: CGFloat) {
    let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startY))
    let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: endY))
    // Hold at the end of the drag to prevent momentum before measuring or capturing.
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
  }

  @MainActor
  func capture(
    _ app: XCUIApplication, scroll: XCUIElement, named name: String, palette: Palette,
    outline: (element: XCUIElement, rgb: UInt32)? = nil
  ) throws -> XCTAttachment {
    let screenshot = app.screenshot()
    let image = try XCTUnwrap(screenshot.image.cgImage)
    let window = app.frame
    let viewport = scroll.frame.intersection(window)
    let scaleX = CGFloat(image.width) / window.width
    let scaleY = CGFloat(image.height) / window.height
    // Sample the scroll view's gutter, including when a sheet is inset from the app window.
    let strip = CGRect(
      x: (viewport.minX - window.minX + 2) * scaleX, y: (viewport.midY - window.minY) * scaleY,
      width: 8 * scaleX, height: 8 * scaleY)
    let gutter = try XCTUnwrap(image.cropping(to: strip.integral))
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let pixels = try XCTUnwrap(
      CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue))
    pixels.draw(gutter, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let red = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self).pointee
    switch palette {
    case .light: XCTAssertGreaterThan(red, 180, "\(name) missing light background")
    case .dark: XCTAssertTrue((12...60).contains(red), "\(name) missing dark background")
    case .night: XCTAssertLessThan(red, 8, "\(name) missing black night background")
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
