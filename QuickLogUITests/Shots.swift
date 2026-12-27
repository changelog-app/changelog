import UIKit
import XCTest
import notify

extension QuickLogScreenshotTests {
  /// Attaches the screen as it is, in light and in dark: one walk, both modes. `light` in the name becomes `dark`;
  /// a name without it is light only. Fails unless the picture shows its mode: by the color at the left edge of
  /// `scroll` (a page, or an alert), else by the brightness of the whole screen. `enter` runs before each mode, for a
  /// screen that can't change while it shows. `check` reads each picture.
  @MainActor
  func shoot(
    _ app: XCUIApplication, scroll: XCUIElement? = nil, named name: String,
    check: (CGImage, Palette) throws -> Void = { _, _ in },
    enter: (Palette) throws -> Void = { _ in }
  ) throws {
    let modes: [Palette] = name.contains("light") ? [.light, .dark] : [.light]
    try capturePalettes(
      app, scroll: scroll, named: name, modes: modes, enter: enter
    ) { shot, mode in
      try check(XCTUnwrap(shot.image.cgImage), mode)
      let attachment = XCTAttachment(screenshot: shot)
      attachment.name = mode == .light ? name : name.replacingOccurrences(of: "light", with: "dark")
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }

  @MainActor
  func capturePalettes(
    _ app: XCUIApplication, scroll: XCUIElement? = nil, named name: String,
    modes: [Palette] = [.light, .dark], enter: (Palette) throws -> Void = { _ in },
    collect: (XCUIScreenshot, Palette) throws -> Void
  ) throws {
    let window = app.frame
    var edge: CGRect?
    func look() throws -> (shot: XCUIScreenshot, red: Int) {
      let shot = app.screenshot()
      let image = try XCTUnwrap(shot.image.cgImage)
      let scale = CGFloat(image.width) / window.width
      let part = try edge.map {
        try XCTUnwrap(
          image.cropping(to: $0.applying(.init(scaleX: scale, y: scale)).integral),
          "\(name): `scroll` is off screen")
      }
      return (shot, try evidenceRGB(in: part ?? image)[0])
    }

    defer { show(.light) }
    for mode in modes {
      try enter(mode)
      show(mode)
      edge = scroll.map { $0.frame.intersection(window) }.map {
        CGRect(x: $0.minX - window.minX + 2, y: $0.midY - window.minY, width: 8, height: 8)
      }
      // Whole screens measured 169 to 244 in light and 25 to 48 in dark (2026-12-27).
      func shows(_ red: Int) -> Bool {
        if edge != nil { return mode == .light ? red > 180 : (12...60).contains(red) }
        return mode == .light ? red > 150 : red < 70
      }
      var now = try look()
      for _ in 0..<40 where !shows(now.red) {
        pause(0.25)
        now = try look()
      }
      pause(0.5)  // Rows, sheets and new colors are still moving.
      now = try look()
      XCTAssertTrue(shows(now.red), "\(name) never turned \(mode) (red \(now.red))")
      try collect(now.shot, mode)
    }
  }

  /// Changes the running app only (`QAHooks.followAppearance`); each launch starts in light.
  func show(_ mode: Palette) {
    notify_post("com.kivarsha.changelog.qa-appearance.\(mode)")
  }

  func pause(_ seconds: TimeInterval) {
    _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Pause")], timeout: seconds)
  }
}
