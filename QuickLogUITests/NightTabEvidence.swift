import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func assertNightTab(_ title: String, in app: XCUIApplication) throws {
    let tabBar = app.tabBars.firstMatch
    let item = tabBar.buttons[title]
    XCTAssertTrue(item.exists)
    XCTAssertFalse(item.isSelected)
    let image = try XCTUnwrap(app.screenshot().image.cgImage)
    let scaleX = CGFloat(image.width) / app.frame.width
    let scaleY = CGFloat(image.height) / app.frame.height

    func crop(_ frame: CGRect) throws -> CGImage {
      let pixels = CGRect(
        x: (frame.minX - app.frame.minX) * scaleX, y: (frame.minY - app.frame.minY) * scaleY,
        width: frame.width * scaleX, height: frame.height * scaleY)
      return try XCTUnwrap(image.cropping(to: pixels.integral))
    }

    let barImage = try crop(tabBar.frame)
    let bar = try pixelCounts(in: barImage)
    if bar.white > 0 {
      // #300: the count stayed 3600 after the glyphs turned amber. Show where the white is, in points.
      let shot = XCTAttachment(image: UIImage(cgImage: barImage))
      shot.name = "night-tab-bar-\(title)"
      shot.lifetime = .keepAlways
      add(shot)
    }
    let box = bar.box.applying(CGAffineTransform(scaleX: 1 / scaleX, y: 1 / scaleY))
    XCTAssertEqual(
      bar.white, 0,
      "Near-white pixels in the night tab bar \(tabBar.frame.integral): box \(box.integral) in bar points, "
        + "items \(tabBar.buttons.allElementsBoundByIndex.map { $0.frame.integral })")
    let frame = item.frame.intersection(tabBar.frame)
    let glyph = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height / 2)
    let label = glyph.offsetBy(dx: 0, dy: glyph.height)
    XCTAssertGreaterThan(try pixelCounts(in: crop(glyph)).amber, 3, "\(title) glyph")
    XCTAssertGreaterThan(try pixelCounts(in: crop(label)).amber, 3, "\(title) label")
  }

  private struct PixelCounts {
    var amber = 0
    var white = 0
    var box = CGRect.null
  }

  private func pixelCounts(in image: CGImage) throws -> PixelCounts {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    var counts = PixelCounts()
    for offset in stride(from: 0, to: context.bytesPerRow * image.height, by: 4) {
      let red = Int(bytes[offset])
      let green = Int(bytes[offset + 1])
      let blue = Int(bytes[offset + 2])
      if abs(red - 0xA8) <= 18, abs(green - 0x72) <= 18, abs(blue - 0x44) <= 18 { counts.amber += 1 }
      if min(red, green, blue) > 200 {
        counts.white += 1
        let pixel = offset / 4
        counts.box = counts.box.union(CGRect(x: pixel % image.width, y: pixel / image.width, width: 1, height: 1))
      }
    }
    return counts
  }
}
