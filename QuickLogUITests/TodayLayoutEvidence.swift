import UIKit
import XCTest

@MainActor
struct TodayLayout {
  let frames: [String: CGRect]
  let tray: CGRect?
  let viewport: CGRect
  let scroll: CGRect
  var clearanceTop: CGFloat { tray?.minY ?? viewport.maxY }

  static func settled(in app: XCUIApplication) throws -> Self {
    for _ in 0..<3 {
      if let layout = Self(snapshot: try app.snapshot()) { return layout }
      _ = XCTWaiter.wait(
        for: [XCTestExpectation(description: "Today layout settles")], timeout: 0.5)
    }
    return try XCTUnwrap(
      Self(snapshot: app.snapshot()), "Missing Today scroll, navigation bar or dock")
  }

  private init?(snapshot: any XCUIElementSnapshot) {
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
    guard let scrollFrame, let navigationFrame, let dock = tray ?? tabFrame else { return nil }
    scroll = scrollFrame
    let top = max(scroll.minY, navigationFrame.maxY)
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

    // At AX sizes the banner sits in the scroll flow; its dismissal moves logPump mid-tap.
    waitForBannerToClear(app)
    for _ in 0..<7 where !logPump.isHittable {
      let above = logPump.frame.midY < scroll.frame.midY
      drag(scroll, from: above ? 0.25 : 0.85, to: above ? 0.85 : 0.25)
    }
    tapWhenEnabled(logPump)
    let start = app.buttons["Start pumping"]
    tapWhenEnabled(start)
    XCTAssertTrue(stopPump.waitForExistence(timeout: Self.busyTimeout))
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
  func assertTodayBottom(
    _ app: XCUIApplication, rows: [String], showsEstimate: Bool
  ) throws {
    let scroll = app.scrollViews.firstMatch
    let ids = rows + (showsEstimate ? ["nextFeedEstimate"] : [])
    guard let bottomID = ids.last else { return XCTFail("No bottom content to check") }
    // Measure one hierarchy per scroll position. Separate live frame queries timed out on a busy simulator.
    var layout = try TodayLayout.settled(in: app)
    func move(from start: CGFloat, to end: CGFloat) throws {
      drag(scroll, from: start, to: end)
      layout = try TodayLayout.settled(in: app)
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

    XCTAssertNotNil(layout.tray)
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
}

extension QuickLogScreenshotTests {
  @MainActor
  func captureEstimate(
    _ app: XCUIApplication, named name: String, palette: Palette
  ) throws -> XCTAttachment {
    let scroll = app.scrollViews.firstMatch
    let stop = app.buttons["stopNursing"]
    let estimate = element("nextFeedEstimate", in: app)
    // After relaunch, wait for the journal before testing the idle state.
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: 10))
    if stop.exists {
      waitForBannerToClear(app)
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
      XCTAssertEqual(scroll.frame.height, before.height, accuracy: 1)
    }
    for attempt in 0...8 {
      let viewport = scroll.frame.intersection(app.frame)
      let bottom = min(viewport.maxY, dockTop(app))
      let fullyVisible = viewport.contains(estimate.frame) && estimate.frame.maxY + 12 <= bottom + 1
      if estimate.exists, fullyVisible, estimate.isHittable {
        assertEstimateContent(estimate, in: scroll)
        let shot = try capture(app, scroll: scroll, named: name, palette: palette)
        try assertEstimateStaysVisibleOnSave(app, estimate: estimate)
        return shot
      }
      if attempt < 8 {
        let visible = min(1, (bottom - scroll.frame.minY) / scroll.frame.height)
        drag(scroll, from: 0.85 * visible, to: 0.25 * visible)
      }
    }
    XCTFail("\(name) did not show the full estimate")
    return try capture(app, scroll: scroll, named: name, palette: palette)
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
    waitForBannerToClear(app)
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
