import UIKit
import XCTest

struct PixelCounts {
  var amber = 0
  var white = 0
  var box = CGRect.null
}

func pixelCounts(in image: CGImage, excluding skipped: [CGRect] = []) throws -> PixelCounts {
  let context = try evidencePixelContext(image, width: image.width, height: image.height)
  defer { withExtendedLifetime(context) {} }
  let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
  var counts = PixelCounts()
  for offset in stride(from: 0, to: context.bytesPerRow * image.height, by: 4) {
    let pixel = offset / 4
    let point = CGPoint(x: pixel % image.width, y: pixel / image.width)
    if skipped.contains(where: { $0.contains(point) }) { continue }
    let red = Int(bytes[offset])
    let green = Int(bytes[offset + 1])
    let blue = Int(bytes[offset + 2])
    // Night tabInactive A87244 or tabSelected E8A15E.
    let inactive = abs(red - 0xA8) <= 24 && abs(green - 0x72) <= 24 && abs(blue - 0x44) <= 24
    let selected = abs(red - 0xE8) <= 24 && abs(green - 0xA1) <= 24 && abs(blue - 0x5E) <= 24
    if inactive || selected {
      counts.amber += 1
    }
    if min(red, green, blue) > 200 {
      counts.white += 1
      counts.box = counts.box.union(CGRect(origin: point, size: CGSize(width: 1, height: 1)))
    }
  }
  return counts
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
