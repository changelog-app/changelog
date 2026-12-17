import UIKit
import XCTest

/// Measures decorative card edges and title ink that XCUI does not expose.
@MainActor
struct TabTitlePixels {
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
    let expected: (Int, Int, Int)
    switch mode {
    case "dark": expected = (0xF5, 0xEA, 0xDB)
    case "night": expected = (0xE8, 0xA1, 0x5E)
    default: expected = (0x2E, 0x24, 0x18)
    }
    let x0 = max(0, column(frame.minX))
    let x1 = min(context.width, column(frame.maxX))
    let y0 = max(0, row(frame.minY))
    let y1 = min(context.height, row(frame.maxY))
    try tour.check(x0 < x1 && y0 < y1, "No pixels in the \(title) frame.")
    var matchCount = 0
    for y in y0..<y1 {
      for x in x0..<x1 {
        let (r, g, b) = rgb(x, y)
        if max(abs(r - expected.0), abs(g - expected.1), abs(b - expected.2)) <= 6 {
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
    for y in start..<end {
      let background = rgb(gutter, y)
      let inside =
        card.filter {
          let sample = rgb($0, y)
          return
            (abs(sample.0 - background.0) + abs(sample.1 - background.1)
            + abs(sample.2 - background.2)) >= 24
        }.count >= 2
      if inside {
        if first == nil { first = y }
      } else if let beginning = first {
        ranges.append(beginning..<y)
        first = nil
      }
    }
    if let first { ranges.append(first..<end) }
    return ranges
  }

  private func row(_ y: CGFloat) -> Int { Int(((y - screen.minY) * scale).rounded()) }
  private func column(_ x: CGFloat) -> Int { Int(((x - screen.minX) * scale).rounded()) }

  private func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
    guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return (0, 0, 0) }
    let offset = y * context.bytesPerRow + x * 4
    return (Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]))
  }
}
