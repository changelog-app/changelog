import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func captureIncreasedContrastEstimate(
    _ palette: Palette, named name: String, rgb: UInt32
  ) throws {
    let app = try launchWithSyntheticJournal(palette)
    add(try captureEstimate(app, named: name, palette: palette, outlineRGB: rgb))
    app.terminate()
  }

  @MainActor
  func captureEstimate(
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
    if outlineRGB != nil {
      // #296: the saved banner covers the estimate's top edge until it dismisses.
      XCTAssertTrue(app.staticTexts["savedBanner"].waitForNonExistence(timeout: 12))
    }
    let estimate = element("nextFeedEstimate", in: app)
    for attempt in 0...8 {
      let viewport = scroll.frame.intersection(app.frame)
      if estimate.exists, viewport.contains(estimate.frame), estimate.isHittable {
        XCTAssertTrue(estimate.label.hasPrefix("Next feed estimate: around "))
        XCTAssertTrue(estimate.label.contains("Every 2 h 30 min, from your setting"))
        return try capture(
          app, scroll: scroll, named: name, palette: palette,
          outline: outlineRGB.map { (estimate, $0) })
      }
      if attempt < 8 { drag(scroll, from: 0.75, to: 0.25) }
    }
    XCTFail("\(name) did not show the full estimate")
    return try capture(app, scroll: scroll, named: name, palette: palette)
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
