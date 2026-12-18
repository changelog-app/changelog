import UIKit
import XCTest

@MainActor
private struct TodayLayout {
  let frames: [String: CGRect]
  let tray: CGRect?
  let viewport: CGRect
  let scroll: CGRect
  var clearanceTop: CGFloat { tray?.minY ?? viewport.maxY }

  init(snapshot: any XCUIElementSnapshot) throws {
    var frames: [String: CGRect] = [:]
    var scrollFrame: CGRect?
    var navigationFrame: CGRect?
    var tabFrame: CGRect?
    func visit(_ node: any XCUIElementSnapshot) {
      if !node.identifier.isEmpty, frames[node.identifier] == nil {
        frames[node.identifier] = node.frame
      }
      switch node.elementType {
      case .scrollView where scrollFrame == nil: scrollFrame = node.frame
      case .navigationBar where navigationFrame == nil: navigationFrame = node.frame
      case .tabBar where tabFrame == nil: tabFrame = node.frame
      default: break
      }
      for child in node.children { visit(child) }
    }
    visit(snapshot)
    self.frames = frames
    tray = frames["logTray"] ?? frames["pinnedTray"]
    scroll = try XCTUnwrap(scrollFrame)
    let top = max(scroll.minY, try XCTUnwrap(navigationFrame).maxY)
    let dock = try XCTUnwrap(tray ?? tabFrame)
    viewport = CGRect(
      x: scroll.minX, y: top, width: scroll.width, height: min(scroll.maxY, dock.minY) - top)
  }

  func normalizedY(_ position: CGFloat) -> CGFloat { (position - scroll.minY) / scroll.height }
}

extension QuickLogScreenshotTests {
  private static let contentSizeArgument = "-UIPreferredContentSizeCategoryName"

  @MainActor
  func relaunchAtAX5(_ app: XCUIApplication) {
    app.terminate()
    app.launchArguments += [
      Self.contentSizeArgument,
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
    let sizeFlag = try XCTUnwrap(ax5Arguments.firstIndex(of: Self.contentSizeArgument))
    let sizeValue = ax5Arguments.index(after: sizeFlag)
    guard ax5Arguments.indices.contains(sizeValue) else {
      return XCTFail("Missing Dynamic Type launch argument value")
    }
    let sizes: [UIContentSizeCategory] = [
      .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge,
      .accessibilityExtraExtraLarge,
    ]
    try assertBothSwitchLabels(app, context: "\(palette.rawValue) AX5")
    for (index, size) in sizes.enumerated() {
      app.terminate()
      var arguments = ax5Arguments
      arguments[sizeValue] = size.rawValue
      app.launchArguments = arguments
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
      try assertSwitchLabelReads(button, expected: "Switch to \(side)", context: context)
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
    try assertTodayBottom(app, rows: ["lastBottle", "lastDiaper"], showsEstimate: false)
    let both = try capture(
      app, scroll: scroll, named: "quick-log-night-ax-both-bottom", palette: .night)
    try assertAXSwitchLabels(app, palette: .night)
    stopAXPump(app)
    XCTAssertTrue(stopNursing.isHittable)

    startAXPump(app)
    stopNursing.tap()
    XCTAssertTrue(stopNursing.waitForNonExistence(timeout: 10))
    assertPinned(app, "stopPumping")
    try assertTodayBottom(app, rows: ["lastDiaper"], showsEstimate: true)
    stopAXPump(app)
    try assertTodayBottom(
      app, rows: ["lastBottle", "lastPump", "lastDiaper"], showsEstimate: true, pinned: false)
    let idle = try capture(
      app, scroll: scroll, named: "quick-log-night-ax-idle-bottom", palette: .night)
    return [both, idle]
  }

  @MainActor
  func snapshotNode(
    _ node: any XCUIElementSnapshot, matching matches: (any XCUIElementSnapshot) -> Bool
  ) -> (any XCUIElementSnapshot)? {
    if matches(node) { return node }
    for child in node.children {
      if let match = snapshotNode(child, matching: matches) { return match }
    }
    return nil
  }

  @MainActor
  func assertPumpBannerClearance(_ app: XCUIApplication) throws {
    XCTAssertTrue(app.staticTexts["savedBanner"].waitForExistence(timeout: 10))
    let tree = try app.snapshot()
    let banner = snapshotNode(tree) {
      $0.identifier == "savedBanner" && $0.label == "Pump saved on this iPhone"
    }
    XCTAssertNotNil(banner, "Pump-stop banner disappeared before the clearance check")
    let scrollFrame = try XCTUnwrap(snapshotNode(tree) { $0.elementType == .scrollView }?.frame)
    let viewport = scrollFrame.intersection(tree.frame)
    let trayFrame = try XCTUnwrap(snapshotNode(tree) { $0.identifier == "logTray" }?.frame)
    let estimateFrame = try XCTUnwrap(
      snapshotNode(tree) { $0.identifier == "nextFeedEstimate" }?.frame)
    XCTAssertFalse(trayFrame.isEmpty)
    XCTAssertFalse(estimateFrame.isEmpty)
    XCTAssertTrue(viewport.contains(estimateFrame))
    XCTAssertLessThanOrEqual(estimateFrame.maxY + 12, trayFrame.minY + 1)
  }

  @MainActor
  func assertTodayBottom(
    _ app: XCUIApplication, rows: [String], showsEstimate: Bool, pinned: Bool = true
  ) throws {
    let scroll = app.scrollViews.firstMatch
    let ids = rows + (showsEstimate ? ["nextFeedEstimate"] : [])
    guard let bottomID = ids.last else { return XCTFail("No bottom content to check") }
    // Measure one hierarchy per scroll position. Separate live frame queries timed out on a busy simulator.
    var layout = try TodayLayout(snapshot: app.snapshot())
    func move(from start: CGFloat, to end: CGFloat) throws {
      drag(scroll, from: start, to: end)
      layout = try TodayLayout(snapshot: app.snapshot())
    }
    func scrollTowardBottom() throws {
      let bounds = layout.viewport
      guard bounds.height > 0, layout.scroll.height > 0 else {
        return XCTFail("Empty Today viewport")
      }
      let start = bounds.minY + bounds.height * 0.88
      let end = bounds.minY + bounds.height * 0.12
      try move(from: layout.normalizedY(start), to: layout.normalizedY(end))
    }
    func clearsTray(_ id: String) -> Bool {
      guard let frame = layout.frames[id], !frame.isEmpty else { return false }
      return layout.viewport.contains(frame) && frame.maxY + 12 <= layout.clearanceTop + 1
        && element(id, in: app).isHittable
    }

    XCTAssertEqual(layout.tray != nil, pinned)
    for _ in 0..<8 {
      let before = layout.frames[bottomID]
      try scrollTowardBottom()
      if layout.frames[bottomID] == before, clearsTray(bottomID) { break }
    }
    XCTAssertTrue(clearsTray(bottomID), "\(bottomID) does not clear the log tray")
    XCTAssertEqual(layout.frames["nextFeedEstimate"] != nil, showsEstimate)
    for id in ids.reversed() {
      for _ in 0..<8 {
        guard let frame = layout.frames[id], !clearsTray(id) else { break }
        let bounds = layout.viewport
        let offset = bounds.midY - frame.midY
        let limit = bounds.height * 0.38
        try move(
          from: layout.normalizedY(bounds.midY),
          to: layout.normalizedY(bounds.midY + min(limit, max(-limit, offset))))
      }
      XCTAssertTrue(clearsTray(id), "\(id) does not clear the log tray")
    }
    for _ in 0..<8 where !clearsTray(bottomID) { try scrollTowardBottom() }
    XCTAssertTrue(clearsTray(bottomID))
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
