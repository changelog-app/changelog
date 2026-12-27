import UIKit
import XCTest
import notify

extension QuickLogScreenshotTests {
  @MainActor
  func captureEstimateDetails() throws {
    let states = [
      ("band", "The typical gap was"), ("sparse", "Automatic needs at least 6"),
      ("midnight", "Your setting adds 3 hours"),
    ]
    for (state, reason) in states {
      try captureDetailsState(state, reason: reason)
    }
    let largest = try launchEstimateDetails("band", ax5: true)
    tapWhenEnabled(try revealEstimate(in: largest))
    XCTAssertTrue(
      largest.navigationBars["Next feed estimate"].waitForExistence(timeout: Self.busyTimeout))
    try shoot(
      largest, named: "estimate-light-details-ax5",
      check: { _, _ in XCTAssertFalse(element("estimateGapStrip", in: largest).exists) })
    largest.terminate()

    let off = try launchEstimateDetails("off")
    defer { off.terminate() }
    let card = try revealEstimate(in: off)
    XCTAssertTrue(card.label.contains("is off"))
    try shoot(off, named: "estimate-light-details-off")
    tapWhenEnabled(card)
    assertFocusedEstimateSettings(in: off)
  }

  @MainActor
  private func launchEstimateDetails(
    _ state: String, ax5: Bool = false
  ) throws -> XCUIApplication {
    let automatic = state == "band" || state == "sparse"
    let time =
      switch state {
      case "sparse": "14:41"
      case "midnight": "00:30"
      default: "13:10"
      }
    var arguments = [
      "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T\(time)",
      "-qaEstimateFixture", state, "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      "-qaEstimateNursing", state == "band" ? "YES" : "NO", "-qaInAppTimersOnly",
      "-nextFeedEstimateMode", automatic ? "automatic" : "fixed",
      "-nextFeedIntervalMinutes", state == "off" ? "0" : (state == "sparse" ? "150" : "180"),
    ]
    if state == "midnight" {
      arguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue]
    }
    arguments += ["-nextFeedLastFixedMinutes", state == "sparse" ? "150" : "0"]
    if state == "sparse" {
      arguments += ["-nextFeedPickedFixedInterval", "YES"]
    }
    if state == "band", !ax5 {
      arguments += ["-qaEstimatePrivacy", "YES", "-qaTestDynamicType", "YES"]
    }
    if ax5 {
      arguments += [
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ]
    }
    return try launchOnFreshSimulator(arguments: arguments)
  }

  @MainActor
  private func captureDetailsState(_ state: String, reason: String) throws {
    let app = try launchEstimateDetails(state)
    defer { app.terminate() }
    let card = try revealEstimate(in: app)
    let navigation = app.navigationBars["Next feed estimate"]
    if state == "midnight" {
      let label = card.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      XCTAssertTrue(label.hasPrefix("Next feed estimate: around 2:30 AM."), label)
      XCTAssertFalse(label.contains("Dec"), label)
      let rendered = try renderedText(in: card)
      XCTAssertTrue(rendered.contains("around"), rendered)
      XCTAssertFalse(rendered.contains("Details"), rendered)
      try shoot(app, named: "estimate-light-midnight")
    }
    tapWhenEnabled(card)
    XCTAssertTrue(navigation.waitForExistence(timeout: Self.busyTimeout))
    let explanation = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", reason)).firstMatch
    XCTAssertTrue(explanation.exists, reason)
    if state == "sparse" { try assertFallbackDetails(in: app) }
    if state == "midnight" {
      let hero = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Around '"))
      let label = hero.firstMatch.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      XCTAssertEqual(label, "Around 2:30 AM")
      assertMidnightAnchor(in: app)
      let rendered = try renderedText(in: app).split(whereSeparator: \.isWhitespace)
        .joined(separator: " ")
      XCTAssertTrue(rendered.contains("Dec 14 at 11:30 PM"), rendered)
      XCTAssertTrue(app.buttons["estimateSettings"].isHittable)
    }
    try shoot(app, named: "estimate-light-details-\(state)")
    guard state == "band" else { return }
    assertEstimateDetailsStayOpen(in: app)
    tapWhenEnabled(navigation.buttons["Close"])
    XCTAssertTrue(navigation.waitForNonExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(try revealEstimate(in: app))
    XCTAssertTrue(navigation.waitForExistence(timeout: Self.busyTimeout))
    let settings = app.buttons["estimateSettings"]
    for _ in 0..<4 where !settings.isHittable { app.swipeUp() }
    tapWhenEnabled(settings)
    assertFocusedEstimateSettings(in: app)
    tapWhenEnabled(app.buttons["settingsDone"])
    tapWhenEnabled(try revealEstimate(in: app))
    XCTAssertTrue(navigation.waitForExistence(timeout: Self.busyTimeout))
    notify_post("com.kivarsha.changelog.qa-estimate-nursing")
    XCTAssertTrue(navigation.waitForNonExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(card.exists)
    try shoot(app, named: "estimate-light-details-running")
  }

  @MainActor
  private func assertMidnightAnchor(in app: XCUIApplication) {
    let anchor = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'The last feed'"))
      .firstMatch
    let spoken = anchor.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    XCTAssertEqual(spoken, "The last feed started on December 14 at 11:30 PM.")
  }

  @MainActor
  private func assertEstimateDetailsStayOpen(in app: XCUIApplication) {
    let nav = app.navigationBars["Next feed estimate"]
    let standard = element("estimateGapStrip", in: app)
    let large = app.staticTexts["Oldest to newest · 48 hours"]
    XCTAssertTrue(standard.exists)
    notify_post("com.kivarsha.changelog.qa-text-size.accessibility1")
    XCTAssertTrue(large.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(standard.exists)
    notify_post("com.kivarsha.changelog.qa-estimate-scene.inactive")
    XCTAssertTrue(nav.waitForNonExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(large.exists)
    XCTAssertFalse(app.buttons["estimateSettings"].exists)
    notify_post("com.kivarsha.changelog.qa-estimate-scene.active")
    XCTAssertTrue(nav.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(large.exists)
    notify_post("com.kivarsha.changelog.qa-text-size.large")
    XCTAssertTrue(standard.waitForExistence(timeout: Self.busyTimeout))
  }

  @MainActor
  private func assertFallbackDetails(in app: XCUIApplication) throws {
    let heading = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH 'Why 2 hours' AND label ENDSWITH '30 minutes?'"))
    XCTAssertTrue(heading.firstMatch.exists)
    XCTAssertTrue(app.staticTexts["4 feeds in 48 hours"].exists)
    XCTAssertTrue(app.staticTexts["Feed starts today"].exists)
    let fallback = app.staticTexts.matching(
      NSPredicate(format: "label CONTAINS 'your last fixed interval of 2 hours'"))
    XCTAssertTrue(fallback.firstMatch.exists)
    let starts = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Feed start,'"))
    let labels = starts.allElementsBoundByIndex.map {
      $0.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    XCTAssertEqual(
      labels, ["6:00 AM", "8:25 AM", "11:00 AM", "2:41 PM"].map { "Feed start, \($0)" })
    XCTAssertTrue(try renderedText(in: app).filter { !$0.isWhitespace }.contains("Why2h30min"))
  }

  @MainActor
  private func revealEstimate(in app: XCUIApplication) throws -> XCUIElement {
    let card = app.buttons["nextFeedEstimate"]
    XCTAssertTrue(card.waitForExistence(timeout: Self.busyTimeout))
    let today = app.scrollViews.firstMatch
    for _ in 0..<6 where !card.isHittable || card.frame.maxY > dockTop(app) {
      drag(today, from: 0.68, to: 0.25)
    }
    XCTAssertGreaterThanOrEqual(card.frame.height, 44)
    return card
  }

  @MainActor
  private func assertFocusedEstimateSettings(in app: XCUIApplication) {
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(app.switches["estimateEnabled"].isHittable)
  }
}

extension QuickLogScreenshotTests {
  @MainActor
  func assertEstimateContent(_ estimate: XCUIElement, in scroll: XCUIElement) {
    XCTAssertTrue(estimate.label.hasPrefix("Next feed estimate: around "))
    XCTAssertTrue(estimate.label.contains("Every 2 hours 30 minutes, from your setting"))
    let version = scroll.staticTexts
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Version "))
    XCTAssertFalse(version.firstMatch.exists, "Today must not show the app version.")
  }

  /// Rows of 0xRRGGBB sRGB pixels inside `rect` (pixels) of a screenshot.
  @MainActor
  func rgbRows(of screenshot: XCUIScreenshot, in rect: CGRect) throws -> [[Int]] {
    let image = try XCTUnwrap(screenshot.image.cgImage?.cropping(to: rect.integral))
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    return (0..<image.height).map { row in
      (0..<image.width).map { column in
        let offset = row * context.bytesPerRow + column * 4
        return (0..<3).reduce(0) { $0 << 8 | Int(data[offset + $1]) }
      }
    }
  }
}
