import UIKit
import XCTest

extension QuickLogScreenshotTests {
  /// Night tab bar: no near-white pixel the app draws, and the selected item is amber.
  /// iOS 26 Liquid Glass draws unselected items with system vibrancy and ignores
  /// `unselectedItemTintColor` and `UITabBarAppearance` normal colours. #300: 3600 near-white pixels
  /// in the Timeline and Growth items, unchanged across image swap, glyph tint and native appearance.
  /// Unselected item frames are out of scope; the requirement covers app-drawn pixels.
  @MainActor
  func assertNightTab(_ title: String, in app: XCUIApplication) throws {
    let tabBar = app.tabBars.firstMatch
    XCTAssertTrue(tabBar.buttons[title].exists)
    XCTAssertFalse(tabBar.buttons[title].isSelected)
    let items = tabBar.buttons.allElementsBoundByIndex
    let selected = try XCTUnwrap(items.first { $0.isSelected }, "No selected tab")
    let image = try XCTUnwrap(app.screenshot().image.cgImage)
    let scaleX = CGFloat(image.width) / app.frame.width
    let scaleY = CGFloat(image.height) / app.frame.height
    let bar = tabBar.frame

    func pixels(_ frame: CGRect, from origin: CGPoint) -> CGRect {
      CGRect(
        x: (frame.minX - origin.x) * scaleX, y: (frame.minY - origin.y) * scaleY,
        width: frame.width * scaleX, height: frame.height * scaleY
      ).integral
    }

    let barImage = try XCTUnwrap(image.cropping(to: pixels(bar, from: app.frame.origin)))
    let system = items.filter { !$0.isSelected }.map { pixels($0.frame, from: bar.origin) }
    let counts = try pixelCounts(in: barImage, excluding: system)
    if counts.white > 0 {
      let shot = XCTAttachment(image: UIImage(cgImage: barImage))
      shot.name = "night-tab-bar-\(title)"
      shot.lifetime = .keepAlways
      add(shot)
    }
    let box = counts.box.applying(CGAffineTransform(scaleX: 1 / scaleX, y: 1 / scaleY))
    XCTAssertEqual(
      counts.white, 0,
      "Near-white app pixels in the night tab bar \(bar.integral) outside unselected items: "
        + "box \(box.integral) in bar points")
    let frame = selected.frame.intersection(bar)
    let glyph = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height / 2)
    for (part, rect) in [("glyph", glyph), ("label", glyph.offsetBy(dx: 0, dy: glyph.height))] {
      let crop = try XCTUnwrap(image.cropping(to: pixels(rect, from: app.frame.origin)))
      XCTAssertGreaterThan(
        try pixelCounts(in: crop, excluding: []).amber, 3, "Selected \(selected.label) \(part)")
    }
  }

  private struct PixelCounts {
    var amber = 0
    var white = 0
    var box = CGRect.null
  }

  private func pixelCounts(in image: CGImage, excluding skipped: [CGRect]) throws -> PixelCounts {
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
      let pixel = offset / 4
      let point = CGPoint(x: pixel % image.width, y: pixel / image.width)
      if skipped.contains(where: { $0.contains(point) }) { continue }
      let rgb = (0..<3).map { Int(bytes[offset + $0]) }
      // Night tabInactive A87244 or tabSelected E8A15E.
      if [[0xA8, 0x72, 0x44], [0xE8, 0xA1, 0x5E]].contains(where: { target in
        zip(rgb, target).allSatisfy { pair in abs(pair.0 - pair.1) <= 24 }
      }) {
        counts.amber += 1
      }
      if (rgb.min() ?? 0) > 200 {
        counts.white += 1
        counts.box = counts.box.union(CGRect(origin: point, size: CGSize(width: 1, height: 1)))
      }
    }
    return counts
  }
}
