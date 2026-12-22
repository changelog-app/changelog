import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func assertAXTray(
    _ app: XCUIApplication, image: CGImage, palette: Palette, named name: String
  ) throws {
    let tray = element("pinnedTray", in: app)
    assertPinned(app, "stopNursing")
    let frame = tray.frame
    let window = app.frame
    let tabTop = app.tabBars.firstMatch.frame.minY
    XCTAssertGreaterThan(frame.minX, window.minX, name)
    XCTAssertLessThan(frame.maxX, window.maxX, name)
    XCTAssertLessThanOrEqual(frame.maxY, tabTop, name)
    XCTAssertTrue(frame.contains(app.buttons["stopNursing"].frame), name)

    let scaleY = CGFloat(image.height) / window.height
    if palette == .night {
      // Include both gutters, all four corners and the gaps around the tray.
      let top = floor((frame.minY - 8 - window.minY) * scaleY)
      let bottom = floor((tabTop - window.minY) * scaleY)
      let band = CGRect(x: 0, y: top, width: CGFloat(image.width), height: bottom - top)
      let crop = try XCTUnwrap(image.cropping(to: band), name)
      let counts = try pixelCounts(in: crop)
      XCTAssertEqual(counts.white, 0, "\(name) near-white pinned band pixels: \(counts.box)")
    }

    try assertAccessoryFill(image, frame: frame, window: window, palette: palette, named: name)
  }

  private func assertAccessoryFill(
    _ image: CGImage, frame: CGRect, window: CGRect, palette: Palette, named name: String
  ) throws {
    let scaleX = CGFloat(image.width) / window.width
    let scaleY = CGFloat(image.height) / window.height
    let tolerance = 4
    let background: [Int] =
      switch palette {
      case .light: [0xF6, 0xEB, 0xD9]
      case .dark: [0x1A, 0x15, 0x0F]
      case .night: [0, 0, 0]
      }
    // The pinned accessory stays inset. Check page color outside it and flat fill inside it.
    let samples = [
      CGPoint(x: (window.minX + frame.minX) / 2, y: frame.midY),
      CGPoint(x: (frame.maxX + window.maxX) / 2, y: frame.midY),
      CGPoint(x: frame.minX + 3, y: frame.minY + 3),
      CGPoint(x: frame.maxX - 3, y: frame.minY + 3),
      CGPoint(x: frame.minX + 3, y: frame.maxY - 3),
      CGPoint(x: frame.maxX - 3, y: frame.maxY - 3),
    ]
    for point in samples {
      let pixel = CGRect(
        x: floor((point.x - window.minX) * scaleX),
        y: floor((point.y - window.minY) * scaleY), width: 1, height: 1)
      let crop = try XCTUnwrap(image.cropping(to: pixel), name)
      let rgb = try evidenceRGB(in: crop)
      XCTAssertTrue(
        zip(rgb, background).allSatisfy { abs($0.0 - $0.1) <= tolerance },
        "\(name) backing at \(point): \(rgb), expected \(background) ± \(tolerance)")
    }
    let recessed: [Int] =
      switch palette {
      case .light: [0xEE, 0xDF, 0xC6]
      case .dark: [0x12, 0x0E, 0x09]
      case .night: [0x14, 0x0D, 0x06]
      }
    for edge in [frame.minY + 3, frame.maxY - 3] {
      let strip = CGRect(
        x: (frame.midX - window.minX - 8) * scaleX, y: (edge - window.minY) * scaleY,
        width: 16 * scaleX, height: 1)
      let rgb = try evidenceRGB(in: XCTUnwrap(image.cropping(to: strip.integral)))
      XCTAssertTrue(
        zip(rgb, recessed).allSatisfy { abs($0.0 - $0.1) <= tolerance },
        "\(name) accessory fill at \(edge): \(rgb), expected \(recessed)")
    }
  }
}
