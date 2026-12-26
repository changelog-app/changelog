import Testing
import UIKit

@MainActor
struct QuickLogGlyphTests {
  @Test func nursingGlyphsDistinguishBothSidesFromNoSide() throws {
    let left = try GlyphInk(QuickLogGlyph.nursing(.left).native)
    let right = try GlyphInk(QuickLogGlyph.nursing(.right).native)
    let both = try GlyphInk(QuickLogGlyph.nursing(.both).native)
    let noSide = try GlyphInk(QuickLogGlyph.nursing(nil).native)
    #expect(left.filled(7, 12) && !left.filled(17, 12))
    #expect(!right.filled(7, 12) && right.filled(17, 12))
    #expect(both.filled(7, 12) && both.filled(17, 12))
    #expect(!noSide.filled(7, 12) && !noSide.filled(17, 12))
    #expect(abs(both.diameter - left.diameter) <= 2)
    #expect(abs(noSide.diameter - left.diameter) <= 2)
  }

  @Test func mixedGlyphHasLeftDotAndRightDrop() throws {
    let mixed = try GlyphInk(QuickLogGlyph.diaper(.mixed).native)
    #expect(mixed.filled(2, 20) && mixed.filled(21, 20))
    #expect(!mixed.filled(2, 17) && mixed.filled(21, 17))
  }

  @Test func diaperAndNursingMenuActionsHaveImages() {
    let diaper = QuickLogMenu.diaper(earlier: {}, log: { _ in })
    let nursing = QuickLogMenu.nursing(earlier: {}, start: { _ in })
    for (menu, titles) in [
      (diaper, ["Wet", "Dirty", "Mixed", "Earlier…"]),
      (nursing, ["Left", "Right", "Both", "No side", "Earlier…"]),
    ] {
      let actions = menu.children.flatMap { item in
        ((item as? UIMenu)?.children ?? [item]).compactMap { $0 as? UIAction }
      }
      #expect(actions.map(\.title) == titles)
      #expect(actions.allSatisfy { $0.image != nil })
    }
  }

  @MainActor
  private struct GlyphInk {
    private static let width = 24
    private static let bytesPerPixel = 4
    let pixels: [UInt8]

    init(_ image: UIImage?) throws {
      let image = try #require(image)
      let size = CGSize(width: Self.width, height: Self.width)
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let bitmap = UIGraphicsImageRenderer(size: size, format: format).image { _ in
        image.withRenderingMode(.alwaysOriginal).draw(in: CGRect(origin: .zero, size: size))
      }
      let raster = try #require(bitmap.cgImage)
      let bitmapInfo =
        CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
      let context = try #require(
        CGContext(
          data: nil, width: Self.width, height: Self.width, bitsPerComponent: 8,
          bytesPerRow: Self.width * Self.bytesPerPixel, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: bitmapInfo))
      context.draw(raster, in: CGRect(origin: .zero, size: size))
      let data = try #require(context.data)
      let start = data.assumingMemoryBound(to: UInt8.self)
      pixels = Array(UnsafeBufferPointer(start: start, count: context.bytesPerRow * context.height))
    }

    var diameter: Int {
      let columns = (0..<Self.width).filter { filled($0, 12) }
      guard let first = columns.first, let last = columns.last else { return 0 }
      return last - first + 1
    }

    func filled(_ col: Int, _ row: Int) -> Bool {
      pixels[(row * Self.width + col) * Self.bytesPerPixel + 3] > 127
    }
  }
}
