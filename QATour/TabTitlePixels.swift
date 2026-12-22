import UIKit
import XCTest

/// Measures timer bands and title ink that XCUI does not expose.
@MainActor
struct TabTitlePixels {
  private struct RGB {
    let red: Int
    let green: Int
    let blue: Int

    func differences(from other: Self) -> Self {
      Self(red: abs(red - other.red), green: abs(green - other.green), blue: abs(blue - other.blue))
    }
  }

  private let screen: CGRect
  private let scale: CGFloat
  private let context: CGContext

  init(screen: CGRect) throws {
    let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    self.context = context
    self.screen = screen
    scale = CGFloat(image.width) / screen.width
  }

  func assertTextPrimary(in frame: CGRect, mode: String, title: String, tour: QATour) throws {
    // Independent expectations from Pebble's sRGB textPrimary tokens.
    let expected: RGB
    switch mode {
    case "dark": expected = RGB(red: 0xF5, green: 0xEA, blue: 0xDB)
    case "night": expected = RGB(red: 0xE8, green: 0xA1, blue: 0x5E)
    default: expected = RGB(red: 0x2E, green: 0x24, blue: 0x18)
    }
    let left = max(0, column(frame.minX))
    let right = min(context.width, column(frame.maxX))
    let top = max(0, row(frame.minY))
    let bottom = min(context.height, row(frame.maxY))
    try tour.check(left < right && top < bottom, "No pixels in the \(title) frame.")
    var matchCount = 0
    for pixelRow in top..<bottom {
      for pixelColumn in left..<right {
        let difference = rgb(pixelColumn, pixelRow).differences(from: expected)
        if max(difference.red, difference.green, difference.blue) <= 6 {
          matchCount += 1
        }
      }
    }
    try tour.check(matchCount >= 12, "\(title) does not render in \(mode) Pebble textPrimary.")
  }

  func assertTimerBand(at centerY: CGFloat, tour: QATour) throws {
    let expected =
      tour.mode == "night"
      ? RGB(red: 0x14, green: 0x0D, blue: 0x06)
      : RGB(red: 0xEE, green: 0xDF, blue: 0xC6)
    let pixelRow = row(centerY)
    try tour.check((0..<context.height).contains(pixelRow), "Timer band outside screen.")
    for edge in [screen.minX + 3, screen.maxX - 3] {
      let difference = rgb(column(edge), pixelRow).differences(from: expected)
      try tour.check(
        max(difference.red, difference.green, difference.blue) <= 4,
        "Expected full-width timer band at \(edge), \(centerY).")
    }
  }

  private func row(_ pointY: CGFloat) -> Int { Int(((pointY - screen.minY) * scale).rounded()) }
  private func column(_ pointX: CGFloat) -> Int { Int(((pointX - screen.minX) * scale).rounded()) }

  private func rgb(_ pixelColumn: Int, _ pixelRow: Int) -> RGB {
    guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else {
      return RGB(red: 0, green: 0, blue: 0)
    }
    let offset = pixelRow * context.bytesPerRow + pixelColumn * 4
    return RGB(
      red: Int(pixels[offset]), green: Int(pixels[offset + 1]), blue: Int(pixels[offset + 2]))
  }
}
