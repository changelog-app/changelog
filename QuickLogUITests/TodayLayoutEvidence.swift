import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func relaunchAtAX5(_ app: XCUIApplication) {
    app.terminate()
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName",
      UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
    ]
    app.launch()
  }

  @MainActor
  func captureNightAX() throws {
    let app = try launchWithSyntheticJournal(.night)
    relaunchAtAX5(app)
    XCTAssertTrue(element("runningFeed", in: app).waitForExistence(timeout: 10))
    assertPinned(app, "stopNursing", "switchSide")
    let today = try capture(
      app, scroll: app.scrollViews.firstMatch, named: "quick-log-night-ax-1", palette: .night,
      pinnedTray: true)
    let tabs = app.tabBars.buttons
    tabs["Timeline"].tap()
    XCTAssertTrue(app.navigationBars["Timeline"].exists)
    let timeline = try capture(
      app, scroll: app.scrollViews.firstMatch, named: "timeline-night-ax-1", palette: .night,
      pinnedTray: true)
    tabs["Growth"].tap()
    XCTAssertTrue(app.navigationBars["Growth"].exists)
    let growth = try capture(
      app, scroll: app.scrollViews.firstMatch, named: "growth-night-ax-1", palette: .night,
      pinnedTray: true)
    tabs["Today"].tap()
    exerciseAXPumpStops(app)
    [today, timeline, growth].forEach(add)
  }

  @MainActor
  func checkDarkAXTray(_ app: XCUIApplication) throws {
    let arguments = app.launchArguments
    relaunchAtAX5(app)
    XCTAssertTrue(
      element("runningFeed", in: app).waitForExistence(timeout: 10),
      "The seeded nursing session must survive the dark AX5 relaunch.")
    for title in ["Today", "Timeline", "Growth"] {
      if title != "Today" {
        app.tabBars.buttons[title].tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10))
      }
      XCTAssertTrue(element("pinnedTray", in: app).waitForExistence(timeout: 10))
      let image = try XCTUnwrap(app.screenshot().image.cgImage)
      try assertAXTray(app, image: image, palette: .dark, named: "\(title) dark AX5")
    }
    app.terminate()
    app.launchArguments = arguments
    app.launch()
  }

  @MainActor
  func assertPinned(_ app: XCUIApplication, _ ids: String...) {
    for id in ids {
      let buttons = app.buttons.matching(identifier: id)
      XCTAssertEqual(buttons.count, 1, id)
      XCTAssertTrue(buttons.firstMatch.isHittable, id)
      let frame = buttons.firstMatch.frame
      XCTAssertGreaterThanOrEqual(frame.width, 44, id)
      XCTAssertGreaterThanOrEqual(frame.height, 44, id)
      XCTAssertLessThanOrEqual(frame.maxY, app.tabBars.firstMatch.frame.minY, id)
    }
  }

  @MainActor
  private func exerciseAXPumpStops(_ app: XCUIApplication) {
    let logPump = app.buttons["logPump"]
    let scroll = app.scrollViews.firstMatch
    let stopPump = app.buttons["stopPumping"]
    let stopNursing = app.buttons["stopNursing"]

    func startPump() {
      for _ in 0..<7 where !logPump.isHittable {
        let above = logPump.frame.midY < scroll.frame.midY
        drag(scroll, from: above ? 0.25 : 0.85, to: above ? 0.85 : 0.25)
      }
      XCTAssertTrue(logPump.isHittable)
      logPump.tap()
      let start = app.buttons["Start pumping"]
      XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 10))
      start.tap()
      if !stopPump.waitForExistence(timeout: 10), start.exists, start.isHittable {
        start.tap()
      }
      XCTAssertTrue(stopPump.waitForExistence(timeout: 10))
    }

    startPump()
    assertPinned(app, "stopPumping", "stopNursing", "switchSide")
    stopPump.tap()
    let skip = app.buttons["skipPumpAmount"]
    XCTAssertTrue(skip.waitForExistence(timeout: 10))
    skip.tap()
    XCTAssertTrue(stopPump.waitForNonExistence(timeout: 10))
    XCTAssertTrue(stopNursing.isHittable)

    startPump()
    stopNursing.tap()
    XCTAssertTrue(stopNursing.waitForNonExistence(timeout: 10))
    assertPinned(app, "stopPumping")
    stopPump.tap()
    XCTAssertTrue(skip.waitForExistence(timeout: 10))
    skip.tap()
    XCTAssertTrue(stopPump.waitForNonExistence(timeout: 10))
  }

  @MainActor
  func captureEstimate(
    _ app: XCUIApplication, named name: String, palette: Palette,
    accessibility: Bool = false, outlineRGB: UInt32? = nil
  ) throws -> XCTAttachment {
    let scroll = app.scrollViews.firstMatch
    let stop = app.buttons["stopNursing"]
    let estimate = element("nextFeedEstimate", in: app)
    // After relaunch, wait for the journal before testing the idle state.
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: 10))
    if stop.exists {
      XCTAssertTrue(app.staticTexts["savedBanner"].waitForNonExistence(timeout: 12))
      XCTAssertTrue(stop.isHittable)
      let before = scroll.frame
      stop.tap()
      XCTAssertTrue(stop.waitForNonExistence(timeout: 10))
      let banner = app.staticTexts["savedBanner"]
      XCTAssertTrue(banner.waitForExistence(timeout: 5))
      XCTAssertTrue(estimate.exists)
      // The settled layout keeps them apart; the banner's insertion animation may still overlap at first
      // (dark ran first on a migrating simulator in ci-ios-screens, run 49825215776).
      // One snapshot per read: the banner can vanish between `exists` and `frame` (#349 run 49934693769:
      // "Failed to get matching snapshot" for savedBanner). Gone counts as apart.
      func apart() -> Bool {
        guard let shown = try? banner.snapshot().frame else { return true }
        return !estimate.frame.intersects(shown)
      }
      var settled = apart()
      for _ in 0..<10 where !settled {
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "layout settles")], timeout: 0.5)
        settled = apart()
      }
      XCTAssertTrue(settled, "Estimate \(estimate.frame) overlaps the saved banner")
      if !accessibility { XCTAssertEqual(scroll.frame.height, before.height, accuracy: 1) }
    }
    if outlineRGB != nil {
      XCTAssertTrue(app.staticTexts["savedBanner"].waitForNonExistence(timeout: 12))
    }
    for attempt in 0...8 {
      let viewport = scroll.frame.intersection(app.frame)
      let bottom = accessibility ? viewport.maxY : min(viewport.maxY, dockTop(app))
      let fullyVisible = viewport.contains(estimate.frame) && estimate.frame.maxY <= bottom
      if estimate.exists, fullyVisible, estimate.isHittable {
        assertEstimateContent(estimate, in: scroll)
        let shot = try capture(
          app, scroll: scroll, named: name, palette: palette,
          outline: outlineRGB.map { (estimate, $0) })
        if !accessibility { assertEstimateStaysVisibleOnSave(app, estimate: estimate) }
        return shot
      }
      if attempt < 8 {
        let visible = min(1, (bottom - scroll.frame.minY) / scroll.frame.height)
        drag(scroll, from: 0.85 * visible, to: 0.25 * visible)
      }
    }
    XCTFail("\(name) did not show the full estimate")
    return try capture(
      app, scroll: scroll, named: name, palette: palette,
      outline: outlineRGB.map { (estimate, $0) })
  }

  @MainActor
  private func assertEstimateContent(_ estimate: XCUIElement, in scroll: XCUIElement) {
    XCTAssertTrue(estimate.label.hasPrefix("Next feed estimate: around "))
    XCTAssertTrue(estimate.label.contains("Every 2 h 30 min, from your setting"))
    let version = scroll.staticTexts
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Version "))
    XCTAssertFalse(version.firstMatch.exists, "Today must not show the app version.")
  }

  @MainActor
  func dockTop(_ app: XCUIApplication) -> CGFloat {
    app.buttons["logBottle"].frame.minY - 56 - 16
  }

  @MainActor
  private func assertEstimateStaysVisibleOnSave(_ app: XCUIApplication, estimate: XCUIElement) {
    XCTAssertTrue(app.staticTexts["savedBanner"].waitForNonExistence(timeout: 12))
    let before = estimate.frame
    app.buttons["logDiaper"].tap()
    let wet = app.buttons["Wet"]
    XCTAssertTrue(wet.wait(for: \.isHittable, toEqual: true, timeout: 10))
    wet.tap()
    let banner = app.staticTexts["savedBanner"]
    XCTAssertTrue(banner.waitForExistence(timeout: 5))
    // One snapshot: the banner dismisses itself after 4 s; a second query missed it on a slow
    // simulator (run 49825215776: "Failed to get matching snapshot" for savedBanner).
    let bannerTop = (try? banner.snapshot())?.frame.minY
    XCTAssertTrue(estimate.isHittable)
    XCTAssertEqual(estimate.frame.maxY, before.maxY, accuracy: 1)
    if let bannerTop { XCTAssertLessThanOrEqual(estimate.frame.maxY, bannerTop) }
  }
}
