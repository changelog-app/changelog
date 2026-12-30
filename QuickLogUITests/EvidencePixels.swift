import UIKit
import XCTest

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
