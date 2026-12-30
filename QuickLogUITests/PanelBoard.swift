import UIKit
import XCTest

/// Several screens in one picture, three in a row, like the mockup boards.
@MainActor
final class PanelBoard {
  private var light: [UIImage] = []
  private var dark: [UIImage] = []

  func add(
    _ app: XCUIApplication, in test: QuickLogScreenshotTests, _ name: String,
    enter: (QuickLogScreenshotTests.Palette) throws -> Void = { _ in }
  ) throws {
    try test.capturePalettes(app, named: name, enter: enter) { shot, mode in
      let size = CGSize(width: 390, height: 390 * shot.image.size.height / shot.image.size.width)
      let small = Self.draw(size) { shot.image.draw(in: CGRect(origin: .zero, size: size)) }
      if mode == .light { light.append(small) } else { dark.append(small) }
    }
  }

  func attach(to test: QuickLogScreenshotTests, named name: String) throws {
    for (panels, name) in [
      (light, name), (dark, name.replacingOccurrences(of: "light", with: "dark")),
    ] {
      let first = try XCTUnwrap(panels.first).size
      let gap: CGFloat = 12
      let columns = min(panels.count, 3)
      let rows = (panels.count + 2) / 3
      let size = CGSize(
        width: CGFloat(columns) * (first.width + gap) + gap,
        height: CGFloat(rows) * (first.height + gap) + gap)
      let board = Self.draw(size) {
        UIColor.gray.setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        for (index, panel) in panels.enumerated() {
          panel.draw(
            at: CGPoint(
              x: gap + CGFloat(index % 3) * (first.width + gap),
              y: gap + CGFloat(index / 3) * (first.height + gap)))
        }
      }
      let attachment = XCTAttachment(
        data: try XCTUnwrap(board.pngData()), uniformTypeIdentifier: "public.png")
      attachment.name = name
      attachment.lifetime = .keepAlways
      test.add(attachment)
    }
  }

  private static func draw(_ size: CGSize, _ body: () -> Void) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.5
    format.opaque = true
    return UIGraphicsImageRenderer(size: size, format: format).image { _ in body() }
  }
}
