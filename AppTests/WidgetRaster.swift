import CoreGraphics
import Testing

enum WidgetRaster {
  static func ink(_ pixels: [UInt8], stride: Int, top: Int, width: Int, height: Int) -> CGRect? {
    var left = width
    var right = -1
    var first = height
    var last = -1
    for scanline in 0..<height {
      let row = (scanline + top) * stride
      for column in 0..<width where pixels[(row + column) * 4 + 3] > 32 {
        left = min(left, column)
        right = max(right, column)
        first = min(first, scanline)
        last = scanline
      }
    }
    guard right >= left else { return nil }
    return CGRect(x: left, y: first, width: right - left + 1, height: last - first + 1)
  }

  static func rgba(_ image: CGImage) throws -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let drawn = pixels.withUnsafeMutableBytes { bytes in
      guard
        let bitmap = CGContext(
          data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
          bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.byteOrder32Big.rawValue
        )
      else { return false }
      bitmap.draw(
        image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
      return true
    }
    try #require(drawn)
    return pixels
  }
}
