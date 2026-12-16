import UIKit
import XCTest

final class QuickLogScreenshotTests: XCTestCase {
  enum Palette {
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
    let timelineLight = try captureTimeline(app, named: "timeline-light-1", palette: .light)

    app.terminate()
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName",
      UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
    ]
    app.launch()
    XCTAssertTrue(feed.waitForExistence(timeout: 10))
    XCTAssertGreaterThan(feed.frame.height, standardFeedHeight)
    let stop = app.buttons["stopNursing"]
    XCTAssertEqual(app.buttons.matching(identifier: "stopNursing").count, 1)
    XCTAssertLessThanOrEqual(stop.frame.maxY, app.tabBars.firstMatch.frame.minY)
    XCTAssertTrue(stop.isHittable)
    XCTAssertGreaterThan(app.buttons["logBottle"].frame.width, standardButtonWidth)
    let accessibility = try captureJournal(
      app, named: "quick-log-ax", palette: .light, diaperKind: "dirty", pinnedControl: stop)
    let timelineAX = try captureTimeline(app, named: "timeline-ax-1", palette: .light)
    logMixedDiaper(app)
    let axEstimate = try captureEstimate(
      app, named: "quick-log-ax-\(accessibility.count + 1)", palette: .light)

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
    XCTAssertTrue(estimate.label.contains("Feed interval"))
    let timers = try exerciseConcurrentTimers(app, mode: "light", palette: .light)
    (light + [lightEstimate] + accessibility + [axEstimate, timelineLight, timelineAX] + timers)
      .forEach(add)
  }

  @MainActor
  func testSyntheticQuickLogDark() throws {
    let app = try launchWithSyntheticJournal(.dark)
    let pages = try captureJournal(app, named: "quick-log-dark", palette: .dark)
    let timeline = try captureTimeline(app, named: "timeline-dark-1", palette: .dark)
    let estimate = try captureEstimate(
      app, named: "quick-log-dark-\(pages.count + 1)", palette: .dark)
    (pages + [estimate, timeline]).forEach(add)
  }

  @MainActor
  func testSyntheticQuickLogNight() throws {
    let app = try launchWithSyntheticJournal(.night)
    let pages = try captureJournal(app, named: "quick-log-night", palette: .night)
    let timeline = try captureTimeline(app, named: "timeline-night-1", palette: .night)
    let estimate = try captureEstimate(
      app, named: "quick-log-night-\(pages.count + 1)", palette: .night)
    app.terminate()
    app.launch()
    let timers = try exerciseConcurrentTimers(app, mode: "night", palette: .night)
    (pages + [estimate, timeline] + timers).forEach(add)
  }

  @MainActor
  func testSyntheticQuickLogIncreasedContrast() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["QUICK_LOG_INCREASED_CONTRAST"] == "1",
      "Run with simulator Increase Contrast enabled."
    )
    let cases: [(Palette, String, UInt32)] = [
      (.light, "quick-log-contrast-light-1", 0x62513C),
      (.night, "quick-log-contrast-night-1", 0xB47C45),
    ]
    for (palette, name, rgb) in cases {
      let app = try launchWithSyntheticJournal(palette)
      add(try captureEstimate(app, named: name, palette: palette, outlineRGB: rgb))
      app.terminate()
    }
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
  private func launchOnFreshSimulator(
    _ palette: Palette, estimateEnabled: Bool = false
  ) throws -> XCUIApplication {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["FRESH_QUICK_LOG_SIMULATOR"] == "1",
      "Capture only on a fresh synthetic simulator."
    )
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-nightPalette", palette == .night ? "on" : "off"]
    if estimateEnabled { app.launchArguments += ["-nextFeedIntervalMinutes", "150"] }
    XCUIDevice.shared.appearance = palette == .dark ? .dark : .light
    app.launch()
    return app
  }

  @MainActor
  private func launchWithSyntheticJournal(_ palette: Palette) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(palette, estimateEnabled: true)
    // Appearance runs and retries can reuse the journal; only a fresh journal has no feeds.
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: 10))
    if app.staticTexts["Nothing here yet. Your first entry starts the day."].exists {
      XCTAssertEqual(
        element("nextFeedEstimate", in: app).label, "Next feed estimate: after the first feed")
    }
    seedJournal(app)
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
  private func seedJournal(_ app: XCUIApplication) {
    let bottle = app.buttons["logBottle"]
    XCTAssertTrue(bottle.waitForExistence(timeout: 10))
    // A previous capture attempt might have stopped inside the concurrent-timer test.
    if app.buttons["stopPumping"].exists {
      app.buttons["stopPumping"].tap()
      app.buttons["skipPumpAmount"].tap()
    }
    bottle.tap()
    let formula = app.buttons["Formula"]
    if !formula.isSelected { formula.tap() }
    app.buttons["amountChip120"].tap()
    let saveBottle = app.buttons["saveBottle"]
    saveBottle.tap()
    assertSaved("Bottle saved on this iPhone", in: app)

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

    app.buttons["logDiaper"].tap()
    app.buttons["Wet"].tap()
    assertSaved("Wet diaper saved on this iPhone", in: app)
  }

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
          XCTAssertTrue(element.label.hasPrefix("Bottle, 120 "))
        } else if element.identifier == "lastDiaper" {
          XCTAssertTrue(element.label.hasPrefix("Diaper, \(diaperKind)"))
        }
        return true
      }
      if remaining.isEmpty {
        return attachments
      }
      // Start inside the records, not on the pinned controls.
      let pinnedTop = (pinnedControl ?? app.buttons["logBottle"]).frame.minY
      let visible = min(1, (pinnedTop - scroll.frame.minY) / scroll.frame.height)
      drag(scroll, from: 0.85 * visible, to: 0.20 * visible)
    }
    XCTFail("\(name) did not show: \(remaining.map(\.debugDescription))")
    return []
  }
}

extension QuickLogScreenshotTests {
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
    assertSaved("Mixed diaper saved on this iPhone", in: app)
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
  private func captureTimeline(
    _ app: XCUIApplication, named name: String, palette: Palette
  ) throws -> XCTAttachment {
    app.tabBars.buttons["Timeline"].tap()
    let running = app.buttons.matching(identifier: "timelineRow").firstMatch
    XCTAssertTrue(running.waitForExistence(timeout: 10))
    XCTAssertTrue(app.navigationBars["Timeline"].exists)
    XCTAssertTrue(running.label.hasPrefix("Nursing"))
    let scroll = app.scrollViews.firstMatch
    let switchSide = app.buttons["switchSide"]
    for _ in 0..<4 where !switchSide.isHittable { drag(scroll, from: 0.7, to: 0.4) }
    XCTAssertTrue(switchSide.isHittable)
    XCTAssertTrue(app.buttons["stopNursing"].isHittable)
    let attachment = try capture(
      app, scroll: app.scrollViews.firstMatch, named: name, palette: palette)
    app.tabBars.buttons["Today"].tap()
    return attachment
  }

  @MainActor
  private func drag(_ scroll: XCUIElement, from startY: CGFloat, to endY: CGFloat) {
    let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startY))
    let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: endY))
    // Hold at the end of the drag to prevent momentum before measuring or capturing.
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
  }

  @MainActor
  func capture(
    _ app: XCUIApplication, scroll: XCUIElement, named name: String, palette: Palette,
    outline: (frame: CGRect, rgb: UInt32)? = nil
  ) throws -> XCTAttachment {
    let screenshot = app.screenshot()
    let image = try XCTUnwrap(screenshot.image.cgImage)
    let window = app.frame
    let viewport = scroll.frame.intersection(window)
    let scaleX = CGFloat(image.width) / window.width
    let scaleY = CGFloat(image.height) / window.height
    // Gutter at x=2–10 pt excludes cards. Its sRGB red channel distinguishes all three backgrounds.
    let strip = CGRect(
      x: 2 * scaleX, y: (viewport.midY - window.minY) * scaleY,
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
      let frame = outline.frame
      // Sample the top dashes between the rounded corners, clear of the estimate text.
      let strip = CGRect(
        x: (frame.midX - 40 - window.minX) * scaleX,
        y: (frame.minY - 2 - window.minY) * scaleY,
        width: 80 * scaleX, height: 6 * scaleY)
      try assertOutline(in: image, strip: strip.integral, rgb: outline.rgb, named: name)
    }
    return attachment
  }

  private func assertOutline(in image: CGImage, strip: CGRect, rgb: UInt32, named name: String)
    throws
  {
    let cropped = try XCTUnwrap(image.cropping(to: strip))
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let pixels = try XCTUnwrap(
      CGContext(
        data: nil, width: cropped.width, height: cropped.height, bitsPerComponent: 8,
        bytesPerRow: cropped.width * 4, space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue))
    pixels.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
    let data = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
    let expected = [16, 8, 0].map { Int((rgb >> $0) & 0xFF) }
    let offsets = stride(from: 0, to: pixels.bytesPerRow * pixels.height, by: 4)
    let matchingPixels = offsets.count { offset in
      expected.indices.allSatisfy { abs(Int(data[offset + $0]) - expected[$0]) <= 8 }
    }
    XCTAssertGreaterThan(matchingPixels, 8, "\(name) missing the textSecondary stroke")
  }
}

extension QuickLogScreenshotTests {
  @MainActor
  private func captureEstimate(
    _ app: XCUIApplication, named name: String, palette: Palette, outlineRGB: UInt32? = nil
  ) throws -> XCTAttachment {
    let scroll = app.scrollViews.firstMatch
    let stop = app.buttons["stopNursing"]
    // After relaunch, wait for the journal before testing the idle state.
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: 10))
    if stop.exists {
      XCTAssertTrue(app.staticTexts["savedBanner"].waitForNonExistence(timeout: 12))
      XCTAssertTrue(stop.isHittable)
      stop.tap()
      XCTAssertTrue(stop.waitForNonExistence(timeout: 10))
    }
    let estimate = element("nextFeedEstimate", in: app)
    for attempt in 0...8 {
      let viewport = scroll.frame.intersection(app.frame)
      if estimate.exists, viewport.contains(estimate.frame), estimate.isHittable {
        XCTAssertTrue(estimate.label.hasPrefix("Next feed estimate: around "))
        XCTAssertTrue(estimate.label.contains("Every 2 h 30 min, from your setting"))
        return try capture(
          app, scroll: scroll, named: name, palette: palette,
          outline: outlineRGB.map { (estimate.frame, $0) })
      }
      if attempt < 8 { drag(scroll, from: 0.75, to: 0.25) }
    }
    XCTFail("\(name) did not show the full estimate")
    return try capture(app, scroll: scroll, named: name, palette: palette)
  }
}
