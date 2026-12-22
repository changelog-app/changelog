import UIKit
import XCTest
import notify

extension QuickLogScreenshotTests {
  @MainActor
  func captureEstimateDetails(_ palette: Palette) throws {
    let states = [
      ("band", "Across 8 feeds"), ("learned", "Only 2 gaps"),
      ("sparse", "Automatic needs at least 6"), ("long", "Long gaps need 10"),
      ("fixed", "Your setting adds 2 hours"), ("midnight", "Your setting adds 3 hours"),
      ("empty", "There’s no feed start"),
    ]
    for (state, reason) in states {
      try captureDetailsState(state, reason: reason, palette: palette)
    }
    if palette == .night {
      let axApp = try launchEstimateDetails("band", palette: .night, ax5: true)
      defer { axApp.terminate() }
      tapWhenEnabled(try revealEstimate(in: axApp))
      XCTAssertTrue(
        axApp.navigationBars["Next feed estimate"].waitForExistence(timeout: Self.busyTimeout))
      XCTAssertFalse(element("estimateGapStrip", in: axApp).exists)
      addEstimateScreenshot(axApp, named: "estimate-night-details-ax5")
    }

    let off = try launchEstimateDetails("off", palette: palette)
    defer { off.terminate() }
    let card = try revealEstimate(in: off)
    XCTAssertTrue(card.label.contains("is off"))
    addEstimateScreenshot(off, named: "estimate-\(palette.rawValue)-details-off")
    tapWhenEnabled(card)
    assertFocusedEstimateSettings(in: off)
  }

  @MainActor
  private func launchEstimateDetails(
    _ state: String, palette: Palette, ax5: Bool = false
  ) throws -> XCUIApplication {
    let automatic = state != "fixed" && state != "midnight" && state != "off"
    let time =
      switch state {
      case "sparse", "long": "14:41"
      case "midnight": "23:30"
      default: "13:10"
      }
    var arguments = [
      "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T\(time)",
      "-qaEstimateFixture", state, "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      "-qaEstimateNursing", state == "band" ? "YES" : "NO", "-qaInAppTimersOnly",
      "-nextFeedEstimateMode", automatic ? "automatic" : "fixed",
    ]
    if state != "long" {
      arguments += [
        "-nextFeedIntervalMinutes", state == "off" ? "0" : (state == "fixed" ? "150" : "180"),
      ]
    }
    if state == "midnight" {
      arguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue]
    }
    arguments += ["-nextFeedLastFixedMinutes", state == "sparse" ? "150" : "0"]
    if ax5 {
      arguments += [
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ]
    }
    return try launchOnFreshSimulator(palette, arguments: arguments)
  }

  @MainActor
  private func captureDetailsState(_ state: String, reason: String, palette: Palette) throws {
    let app = try launchEstimateDetails(state, palette: palette)
    defer { app.terminate() }
    let card = try revealEstimate(in: app)
    let navigation = app.navigationBars["Next feed estimate"]
    if state == "midnight" {
      let label = card.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      XCTAssertTrue(label.hasPrefix("Next feed estimate: around 2:00 AM."), label)
      XCTAssertFalse(label.contains("Dec"), label)
      let rendered = try renderedText(in: card)
      XCTAssertTrue(rendered.contains("Details"), rendered)
      addEstimateScreenshot(app, named: "estimate-\(palette.rawValue)-midnight")
    }
    tapWhenEnabled(card)
    XCTAssertTrue(navigation.waitForExistence(timeout: Self.busyTimeout))
    let explanation = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", reason)).firstMatch
    XCTAssertTrue(explanation.exists, reason)
    try assertFallbackDetails(state, in: app)
    if state == "midnight" {
      let hero = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Around '"))
      let label = hero.firstMatch.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      XCTAssertEqual(label, "Around 2:00 AM")
      XCTAssertTrue(app.buttons["estimateSettings"].isHittable)
    }
    addEstimateScreenshot(app, named: "estimate-\(palette.rawValue)-details-\(state)")
    guard state == "band" else { return }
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
    addEstimateScreenshot(app, named: "estimate-\(palette.rawValue)-details-running")
  }

  @MainActor
  private func assertFallbackDetails(_ state: String, in app: XCUIApplication) throws {
    let visibleTitle: String
    switch state {
    case "sparse":
      visibleTitle = "Why2h30min"
      let heading = app.staticTexts.matching(
        NSPredicate(format: "label BEGINSWITH 'Why 2 hours' AND label ENDSWITH '30 minutes?'"))
      XCTAssertTrue(heading.firstMatch.exists)
      XCTAssertTrue(app.staticTexts["4 feeds in 48 hours"].exists)
      XCTAssertTrue(app.staticTexts["Feed starts today"].exists)
      let starts = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Feed start,'"))
      let labels = starts.allElementsBoundByIndex.map {
        $0.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      }
      XCTAssertEqual(
        labels, ["6:00 AM", "8:25 AM", "11:00 AM", "2:41 PM"].map { "Feed start, \($0)" })
    case "long":
      visibleTitle = "Whythedefault3h"
      XCTAssertTrue(app.staticTexts["Why the default 3 hours?"].exists)
      let lead = "The typical gap of 5 hours exceeds 4 hours"
      let reason = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", lead))
      XCTAssertTrue(reason.firstMatch.exists)
      XCTAssertTrue(
        app.staticTexts[
          "With fewer than 10 feeds, Automatic adds the default 3 hours to the latest feed start."
        ].exists)
    default: return
    }
    XCTAssertTrue(try renderedText(in: app).filter { !$0.isWhitespace }.contains(visibleTitle))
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

  @MainActor
  private func addEstimateScreenshot(_ app: XCUIApplication, named name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor
  func captureIncreasedContrastEstimate(
    _ palette: Palette, named name: String, rgb: UInt32
  ) throws -> XCTAttachment {
    let app = try launchWithSyntheticJournal(palette)
    defer { app.terminate() }
    return try captureEstimate(app, named: name, palette: palette, outlineRGB: rgb)
  }

  @MainActor
  func assertEstimateOutline(
    _ estimate: XCUIElement, scale: CGFloat, rgb: UInt32, named name: String
  ) throws {
    // Rows at the frame's top edge, middle 80 pt: the stroke row holds ~9 dashes (126 px at 3x in run
    // 49750324412). Footnote text in the same colour peaks at 72 px a row, 40 pt lower.
    let frame = estimate.frame
    let band = CGRect(
      x: (frame.midX - 40) * scale, y: (frame.minY - 4) * scale,
      width: 80 * scale, height: 12 * scale)
    let pixels = try rgbRows(of: XCUIScreen.main.screenshot(), in: band)
    let expected = [16, 8, 0].map { Int((rgb >> $0) & 0xFF) }
    var bestRow = -1
    var bestCount = 0
    for (index, row) in pixels.enumerated() {
      let mask = row.map { color in
        expected.indices.allSatisfy { abs((color >> (16 - 8 * $0) & 0xFF) - expected[$0]) <= 8 }
      }
      let dashes = zip([false] + mask, mask).count { pair in !pair.0 && pair.1 }
      let count = mask.count { $0 }
      if dashes >= 4, count > bestCount {
        bestRow = index
        bestCount = count
      }
    }
    // Standard outline 957F62 here means Increase Contrast was not applied.
    let colors = Dictionary(grouping: pixels.joined()) { $0 }.mapValues(\.count)
      .filter { ![0xFFF8EC, 0xF6EBD9, 0x000000].contains($0.key) }
      .sorted { $0.value > $1.value }.prefix(4)
      .map { String(format: "%06lX×%ld", $0.key, $0.value) }.joined(separator: ", ")
    XCTAssertGreaterThan(
      bestCount, Int(30 * scale),
      "\(name) missing the dashed \(String(format: "%06X", rgb)) stroke near frame \(frame); "
        + "best row \(bestRow) of \(pixels.count); band also holds \(colors)"
    )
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
