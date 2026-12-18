import UIKit
import Vision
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
    let bottom = try exerciseAXPumpStops(app)
    ([today, timeline, growth] + bottom).forEach(add)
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
    app.tabBars.buttons["Today"].tap()
    startAXPump(app)
    try assertAXSwitchLabels(app, palette: .dark)
    stopAXPump(app)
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
  func startAXPump(_ app: XCUIApplication) {
    let logPump = app.buttons["logPump"]
    let scroll = app.scrollViews.firstMatch
    let stopPump = app.buttons["stopPumping"]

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

  @MainActor
  func stopAXPump(_ app: XCUIApplication) {
    let stopPump = app.buttons["stopPumping"]
    stopPump.tap()
    let skip = app.buttons["skipPumpAmount"]
    XCTAssertTrue(skip.waitForExistence(timeout: 10))
    skip.tap()
    XCTAssertTrue(stopPump.waitForNonExistence(timeout: 10))
  }

  @MainActor
  func assertAXSwitchLabels(_ app: XCUIApplication, palette: Palette) throws {
    let ax5Arguments = app.launchArguments
    let sizes: [UIContentSizeCategory] = [
      .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge,
      .accessibilityExtraExtraLarge,
    ]
    try assertBothSwitchLabels(app, context: "\(palette.rawValue) AX5")
    for (index, size) in sizes.enumerated() {
      app.terminate()
      app.launchArguments = Array(ax5Arguments.dropLast()) + [size.rawValue]
      app.launch()
      try assertBothSwitchLabels(app, context: "\(palette.rawValue) AX\(index + 1)")
    }
    app.terminate()
    app.launchArguments = ax5Arguments
    app.launch()
    XCTAssertTrue(app.buttons["stopPumping"].waitForExistence(timeout: 10))
  }

  @MainActor
  private func assertBothSwitchLabels(_ app: XCUIApplication, context: String) throws {
    let button = app.buttons["switchSide"]
    XCTAssertTrue(app.buttons["stopPumping"].waitForExistence(timeout: 10), context)
    assertPinned(app, "switchSide", "stopNursing", "stopPumping")
    for side in ["left", "right"] {
      // XCUI's label reports the full string even if SwiftUI truncates the text.
      let image = try XCTUnwrap(button.screenshot().image.cgImage)
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = false
      try VNImageRequestHandler(cgImage: image).perform([request])
      let lines = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
      let text = lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
      XCTAssertLessThanOrEqual(lines.count, 2, context)
      XCTAssertEqual(
        text.split(whereSeparator: \.isWhitespace).joined(separator: " "),
        "Switch to \(side)", context)
      button.tap()
      let switched = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "label == %@", "Nursing, \(side) side"),
        object: element("runningFeed", in: app))
      XCTAssertEqual(XCTWaiter.wait(for: [switched], timeout: 10), .completed, context)
    }
  }

  @MainActor
  private func exerciseAXPumpStops(_ app: XCUIApplication) throws -> [XCTAttachment] {
    let scroll = app.scrollViews.firstMatch
    let stopNursing = app.buttons["stopNursing"]

    startAXPump(app)
    assertPinned(app, "stopPumping", "stopNursing", "switchSide")
    assertTodayBottom(app, rows: ["lastBottle", "lastDiaper"], showsEstimate: false)
    let both = try capture(
      app, scroll: scroll, named: "quick-log-night-ax-both-bottom", palette: .night)
    try assertAXSwitchLabels(app, palette: .night)
    stopAXPump(app)
    XCTAssertTrue(stopNursing.isHittable)

    startAXPump(app)
    stopNursing.tap()
    XCTAssertTrue(stopNursing.waitForNonExistence(timeout: 10))
    assertPinned(app, "stopPumping")
    assertTodayBottom(app, rows: ["lastDiaper"], showsEstimate: true)
    stopAXPump(app)
    assertTodayBottom(
      app, rows: ["lastBottle", "lastPump", "lastDiaper"], showsEstimate: true, pinned: false)
    let idle = try capture(
      app, scroll: scroll, named: "quick-log-night-ax-idle-bottom", palette: .night)
    return [both, idle]
  }

  @MainActor
  func assertPumpBannerClearance(_ app: XCUIApplication) throws {
    XCTAssertTrue(app.staticTexts["savedBanner"].waitForExistence(timeout: 10))
    let tree = try app.snapshot()
    func find(
      _ node: any XCUIElementSnapshot, matching matches: (any XCUIElementSnapshot) -> Bool
    ) -> (any XCUIElementSnapshot)? {
      if matches(node) { return node }
      for child in node.children {
        if let match = find(child, matching: matches) { return match }
      }
      return nil
    }

    XCTAssertNotNil(
      find(tree) { $0.identifier == "savedBanner" && $0.label == "Pump saved on this iPhone" },
      "Pump-stop banner disappeared before the clearance check")
    let scrollFrame = try XCTUnwrap(find(tree) { $0.elementType == .scrollView }?.frame)
    let viewport = scrollFrame.intersection(tree.frame)
    let trayFrame = try XCTUnwrap(find(tree) { $0.identifier == "logTray" }?.frame)
    let estimateFrame = try XCTUnwrap(find(tree) { $0.identifier == "nextFeedEstimate" }?.frame)
    XCTAssertFalse(trayFrame.isEmpty)
    XCTAssertFalse(estimateFrame.isEmpty)
    XCTAssertTrue(viewport.contains(estimateFrame))
    XCTAssertLessThanOrEqual(estimateFrame.maxY + 12, trayFrame.minY + 1)
  }

  @MainActor
  func assertTodayBottom(
    _ app: XCUIApplication, rows: [String], showsEstimate: Bool, pinned: Bool = true
  ) {
    let scroll = app.scrollViews.firstMatch
    let estimate = element("nextFeedEstimate", in: app)
    let tray = todayTray(in: app)
    let ids = rows + (showsEstimate ? ["nextFeedEstimate"] : [])
    guard let bottomID = ids.last else { return XCTFail("No bottom content to check") }
    let bottom = element(bottomID, in: app)

    func viewport() -> CGRect {
      let top = max(scroll.frame.minY, app.navigationBars.firstMatch.frame.maxY)
      let bottom = min(scroll.frame.maxY, dockTop(app))
      return CGRect(
        x: scroll.frame.minX, y: top, width: scroll.frame.width, height: bottom - top)
    }

    func scrollTowardBottom() {
      let bounds = viewport()
      guard bounds.height > 0 else { return }
      let start = (bounds.minY + bounds.height * 0.88 - scroll.frame.minY) / scroll.frame.height
      let end = (bounds.minY + bounds.height * 0.12 - scroll.frame.minY) / scroll.frame.height
      drag(scroll, from: start, to: end)
    }

    func clearsTray(_ target: XCUIElement) -> Bool {
      guard target.exists else { return false }
      let frame = target.frame
      return !frame.isEmpty && viewport().contains(frame) && target.isHittable
        && frame.maxY + 12 <= (tray.exists ? tray.frame.minY : viewport().maxY) + 1
    }

    XCTAssertEqual(tray.exists, pinned)
    for _ in 0..<8 {
      let before = bottom.exists ? bottom.frame : .null
      scrollTowardBottom()
      if clearsTray(bottom), bottom.frame == before { break }
    }
    XCTAssertTrue(clearsTray(bottom), "\(bottomID) does not clear the log tray")
    XCTAssertEqual(estimate.exists, showsEstimate)
    for id in ids.reversed() {
      let target = element(id, in: app)
      for _ in 0..<8 {
        guard target.exists, !clearsTray(target) else { break }
        let bounds = viewport()
        let offset = (bounds.midY - target.frame.midY) / scroll.frame.height
        let start = (bounds.midY - scroll.frame.minY) / scroll.frame.height
        let limit = bounds.height * 0.38 / scroll.frame.height
        drag(scroll, from: start, to: start + min(limit, max(-limit, offset)))
      }
      XCTAssertTrue(clearsTray(target), "\(id) does not clear the log tray")
    }
    for _ in 0..<8 where !clearsTray(bottom) { scrollTowardBottom() }
    XCTAssertTrue(clearsTray(bottom))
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
      let banner = app.staticTexts["savedBanner"]
      XCTAssertTrue(banner.waitForExistence(timeout: 5))
      XCTAssertTrue(stop.waitForNonExistence(timeout: 10))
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
      let fullyVisible = viewport.contains(estimate.frame) && estimate.frame.maxY + 12 <= bottom + 1
      if estimate.exists, fullyVisible, estimate.isHittable {
        assertEstimateContent(estimate, in: scroll)
        let shot = try capture(
          app, scroll: scroll, named: name, palette: palette,
          outline: outlineRGB.map { (estimate, $0) })
        if !accessibility { try assertEstimateStaysVisibleOnSave(app, estimate: estimate) }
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
    let tray = todayTray(in: app)
    return tray.exists ? tray.frame.minY : app.tabBars.firstMatch.frame.minY
  }

  @MainActor
  private func todayTray(in app: XCUIApplication) -> XCUIElement {
    let tray = element("logTray", in: app)
    return tray.exists ? tray : element("pinnedTray", in: app)
  }

  @MainActor
  private func assertEstimateStaysVisibleOnSave(
    _ app: XCUIApplication, estimate: XCUIElement
  ) throws {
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
    let bannerTop = try banner.snapshot().frame.minY
    XCTAssertTrue(estimate.isHittable)
    XCTAssertEqual(estimate.frame.maxY, before.maxY, accuracy: 1)
    XCTAssertLessThanOrEqual(estimate.frame.maxY, bannerTop)
    XCTAssertLessThanOrEqual(estimate.frame.maxY + 12, dockTop(app) + 1)
  }
}
