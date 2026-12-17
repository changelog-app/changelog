import UIKit
import XCTest

/// Measures decorative card edges and title ink that XCUI does not expose.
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

  func firstSurface(from start: CGFloat, to end: CGFloat) throws -> CGFloat {
    guard let edge = runs(from: start, to: end).first(where: { $0.count >= Int(scale * 3) }) else {
      throw QATour.Gap(status: .failed, reason: "No card surface below the navigation bar.")
    }
    return screen.minY + CGFloat(edge.lowerBound) / scale
  }

  func spaceBetweenSurfaces(from start: CGFloat, to end: CGFloat) throws -> CGFloat {
    let surfaces = runs(from: start, to: end).filter { $0.count >= Int(scale * 3) }
    guard surfaces.count == 2 else {
      throw QATour.Gap(
        status: .failed, reason: "Expected two card surfaces, found \(surfaces.count).")
    }
    return CGFloat(surfaces[1].lowerBound - surfaces[0].upperBound) / scale
  }

  private func runs(from start: CGFloat, to end: CGFloat) -> [Range<Int>] {
    let start = max(0, row(start))
    let end = min(context.height, row(end))
    guard start < end else { return [] }
    let gutter = column(screen.minX + 8)
    // Compare the gutter with three points away from rounded corners and leading glyphs.
    let card = [0.55, 0.65, 0.75].map { column(screen.minX + screen.width * $0) }
    var ranges: [Range<Int>] = []
    var first: Int?
    for pixelRow in start..<end {
      let background = rgb(gutter, pixelRow)
      let inside =
        card.filter {
          let difference = rgb($0, pixelRow).differences(from: background)
          return difference.red + difference.green + difference.blue >= 24
        }.count >= 2
      if inside {
        if first == nil { first = pixelRow }
      } else if let beginning = first {
        ranges.append(beginning..<pixelRow)
        first = nil
      }
    }
    if let first { ranges.append(first..<end) }
    return ranges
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
