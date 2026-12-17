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
        try pixelCounts(in: crop).amber, 3, "Selected \(selected.label) \(part)")
    }
  }
}
