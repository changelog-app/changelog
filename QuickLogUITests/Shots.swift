import UIKit
import XCTest

extension QuickLogScreenshotTests {
  /// Attaches the screen as it is, in light and in dark: one walk, both modes. `light` in the name becomes `dark`;
  /// a name without it is light only. Fails unless the picture shows its mode: with `scroll`, by the page color in
  /// its gutter; else the light picture must be brighter than the dark one. `enter` runs before each mode, for a
  /// screen that can't change while it shows. `check` reads each picture.
  @MainActor
  func shoot(
    _ app: XCUIApplication, scroll: XCUIElement? = nil, named name: String,
    check: (CGImage, Palette) throws -> Void = { _, _ in },
    enter: (Palette) throws -> Void = { _ in }
  ) throws {
    let window = app.frame
    let gutter = scroll.map { $0.frame.intersection(window) }.map {
      CGRect(x: $0.minX - window.minX + 2, y: $0.midY - window.minY, width: 8, height: 8)
    }
    func look() throws -> (shot: XCUIScreenshot, red: Int) {
      let shot = app.screenshot()
      let image = try XCTUnwrap(shot.image.cgImage)
      let scale = CGFloat(image.width) / window.width
      let part = gutter.flatMap {
        image.cropping(to: $0.applying(.init(scaleX: scale, y: scale)).integral)
      }
      return (shot, try evidenceRGB(in: part ?? image)[0])
    }

    let dark = XCUIDevice.shared.appearance == .dark
    let modes: [Palette] =
      if !name.contains("light") { [.light] } else { dark ? [.dark, .light] : [.light, .dark] }
    XCTAssertTrue(modes.count == 2 || gutter != nil, "\(name) needs `scroll` to check its one mode")
    var other: Int?
    for mode in modes {
      try enter(mode)
      show(mode)
      func shows(_ red: Int) -> Bool {
        if gutter != nil { return mode == .light ? red > 180 : (12...60).contains(red) }
        guard let other else { return true }
        return mode == .light ? red > other + 10 : red < other - 10
      }
      var now = try look()
      for _ in 0..<40 where !shows(now.red) {
        pause(0.25)
        now = try look()
      }
      pause(0.5)  // Rows, sheets and new colors are still moving.
      now = try look()
      XCTAssertTrue(shows(now.red), "\(name) never turned \(mode) (red \(now.red))")
      other = now.red
      try check(XCTUnwrap(now.shot.image.cgImage), mode)
      let attachment = XCTAttachment(screenshot: now.shot)
      attachment.name = mode == .light ? name : name.replacingOccurrences(of: "light", with: "dark")
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }

  @MainActor
  func show(_ mode: Palette) {
    let wanted: XCUIDevice.Appearance = mode == .dark ? .dark : .light
    if XCUIDevice.shared.appearance != wanted { XCUIDevice.shared.appearance = wanted }
  }

  func pause(_ seconds: TimeInterval) {
    _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Pause")], timeout: seconds)
  }
}
