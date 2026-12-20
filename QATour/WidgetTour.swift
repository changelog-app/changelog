import UIKit
import XCTest

extension ShippedFlowsTests {
  @MainActor
  func quickLogWidget(_ tour: QATour) {
    for fixture in QuickLogFixture.allCases {
      tour.launch("light", extra: quickLogFaceArguments(fixture, mode: "light"))
      tour.step("widget-quick-log-\(fixture.rawValue)", audit: true, flow: "widget") {
        for size in [HomeSize.small, .medium] {
          let face = tour.element("widget-\(size.rawValue)")
          try tour.require(face)
          let labels = face.buttons.allElementsBoundByIndex.map(\.label).sorted()
          try tour.check(labels == fixture.buttons(for: size), "\(size) buttons: \(labels)")
          if fixture == .practice { try tour.require(face.staticTexts["Practice"]) }
          if fixture == .unavailable { try tour.require(face.staticTexts["Unavailable"]) }
        }
        if fixture == .practice || fixture == .unavailable {
          tour.note = "Check that every button opens Changelog without logging."
          return
        }
        tour.note =
          "On device, check Tinted and Clear. Verify Bottle opens without saving. "
          + "Run both timers, stop each separately and check both widgets refresh."
      }
    }
  }

  @MainActor
  func widgetDayLine(_ tour: QATour) {
    for (state, kind) in [("idle", "bottle"), ("running", "left"), ("right", "right")] {
      tour.launch("light", extra: widgetFaceArguments(state, mode: "light"))
      tour.step("widget-day-line-\(kind)", audit: true, flow: "widget") {
        let face = tour.element("widget-small")
        try tour.require(face)
        let lines = face.descendants(matching: .any)
          .matching(NSPredicate(format: "label == %@", "Last 12 hours"))
        try tour.check(lines.count == 1, "Expected one day line VoiceOver stop")
        let value = lines.firstMatch.value as? String ?? ""
        try tour.check(value.contains("5 feeds and 5 diapers"), value)
        try tour.check(value.contains("Nursing in progress") == (state != "idle"), value)
        let head = state == "idle" ? "Last feed, bottle" : "Nursing, \(kind) side"
        try tour.require(
          face.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", head)).firstMatch)
        try checkGlyph(kind, in: face, tour: tour)
        tour.note = "On device, check Tinted and Clear styles and times-only StandBy."
      }
    }
  }

  // The decorative head chip isn't an accessibility element. In the light fixture the bottle
  // has ink on both sides; running nursing fills the active half of the circle in white.
  @MainActor
  private func checkGlyph(_ kind: String, in face: XCUIElement, tour: QATour) throws {
    let image = try XCTUnwrap(face.screenshot().image.cgImage)
    let scale = CGFloat(image.width) / 164
    // 16 pt margin + 14 pt chip radius, centred on a 16 pt glyph.
    let rect = CGRect(x: 22 * scale, y: 22 * scale, width: 16 * scale, height: 16 * scale)
    let glyph = try XCTUnwrap(image.cropping(to: rect))
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 16,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    context.draw(glyph, in: CGRect(x: 0, y: 0, width: 16, height: 16))
    let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    func ink(_ columns: Range<Int>) -> Int {
      (0..<256).count { index in
        columns.contains(index % 16)
          && (kind == "bottle" ? pixels[index] < 140 : pixels[index] > 180)
      }
    }
    let left = ink(0..<8)
    let right = ink(8..<16)
    let matches =
      switch kind {
      case "left": left > 2 * right
      case "right": right > 2 * left
      default: min(left, right) > 8 && max(left, right) < 2 * min(left, right)
      }
    try tour.check(matches, "Expected \(kind) glyph. Ink: left \(left), right \(right)")
  }
}
