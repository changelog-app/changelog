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

  func assertEstimateOutline(
    in image: CGImage, window: CGRect, outline: (frame: CGRect, rgb: UInt32), named name: String
  ) throws {
    let scaleX = CGFloat(image.width) / window.width
    let scaleY = CGFloat(image.height) / window.height
    let frame = outline.frame
    // Sample the top dashes between the rounded corners, clear of the estimate text.
    let strip = CGRect(
      x: (frame.midX - 40 - window.minX) * scaleX,
      y: (frame.minY - 2 - window.minY) * scaleY,
      width: 80 * scaleX, height: 6 * scaleY)
    let cropped = try XCTUnwrap(image.cropping(to: strip.integral))
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let pixels = try XCTUnwrap(
      CGContext(
        data: nil, width: cropped.width, height: cropped.height, bitsPerComponent: 8,
        bytesPerRow: cropped.width * 4, space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue))
    pixels.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
    let data = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
    let expected = [16, 8, 0].map { Int((outline.rgb >> $0) & 0xFF) }
    let offsets = stride(from: 0, to: pixels.bytesPerRow * pixels.height, by: 4)
    let matchingPixels = offsets.count { offset in
      expected.indices.allSatisfy { abs(Int(data[offset + $0]) - expected[$0]) <= 8 }
    }
    // #296: 0 matches twice. Name the colours the strip does hold (standard outline 957F62 = contrast not applied).
    let colors = Dictionary(grouping: offsets) { offset in
      (0..<3).reduce(0) { $0 << 8 | Int(data[offset + $1]) }
    }.mapValues(\.count).sorted { $0.value > $1.value }.prefix(4)
      .map { String(format: "%06lX×%ld", $0.key, $0.value) }.joined(separator: ", ")
    XCTAssertGreaterThan(
      matchingPixels, 8,
      "\(name) missing the textSecondary stroke \(String(format: "%06X", outline.rgb)); strip holds \(colors)")
  }
}
