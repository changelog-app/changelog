import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func assertDarkTab(_ title: String, in app: XCUIApplication) throws {
    let tabs = app.tabBars.firstMatch.buttons
    XCTAssertTrue(tabs[title].isHittable)
    XCTAssertFalse(tabs[title].isSelected)
    let selected = try XCTUnwrap(tabs.allElementsBoundByIndex.first { $0.isSelected })
    let screenshot = selected.screenshot()
    let image = try XCTUnwrap(screenshot.image.cgImage)
    let glyph = CGRect(x: 0, y: 0, width: image.width, height: image.height / 2)
    for (part, rect) in [("glyph", glyph), ("label", glyph.offsetBy(dx: 0, dy: glyph.height))] {
      let pixels = try rgbRows(of: screenshot, in: rect).joined()
      let matches = pixels.count { pixel in
        [0, 8, 16].allSatisfy { abs(((pixel >> $0) & 255) - ((0xF5EADB >> $0) & 255)) <= 12 }
      }
      XCTAssertGreaterThan(matches, 3, "Selected \(selected.label) \(part)")
    }
  }
}

func evidenceRGB(in image: CGImage) throws -> [Int] {
  let context = try evidencePixelContext(image, width: 1, height: 1)
  defer { withExtendedLifetime(context) {} }
  let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
  return (0..<3).map { Int(bytes[$0]) }
}

private func evidencePixelContext(_ image: CGImage, width: Int, height: Int) throws -> CGContext {
  let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
  let context = try XCTUnwrap(
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: space,
      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue))
  context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
  return context
}
