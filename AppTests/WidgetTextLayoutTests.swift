import SwiftUI
import Testing

@MainActor
struct WidgetTextLayoutTests {
  @Test func boldTextWidensInk() throws {
    let size = CGSize(width: 300, height: 48)
    let text = Text("Bold Text changes width").font(.body)
    let regular = try WidgetTextLayout.read(
      text.environment(\.legibilityWeight, .regular), size: size)
    let bold = try WidgetTextLayout.read(text.environment(\.legibilityWeight, .bold), size: size)
    let regularWidth = try #require(regular.lines.first).bounds.width
    let boldWidth = try #require(bold.lines.first).bounds.width
    #expect(boldWidth > regularWidth)
  }

  @Test func resolvesTextOriginsBeforeCheckingInk() throws {
    let size = CGSize(width: 160, height: 48)
    let text = Text("MMMM").font(.system(size: 14))
    for (offset, overlaps) in [(0.0, true), (70, false)] {
      let face = ZStack(alignment: .leading) {
        text
        text.padding(.leading, offset)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      let reading = try WidgetTextLayout.read(face, size: size)
      #expect(reading.lines.count == 2)
      let violations = reading.violations(in: size, minimumTexts: 2)
      #expect(violations.isEmpty == !overlaps, "\(violations)")
    }
  }

  @Test func detectsTruncationAndMissingText() throws {
    let size = CGSize(width: 50, height: 48)
    let fit = try WidgetTextLayout.read(Text("Short"), size: size)
    #expect(fit.violations(in: size, minimumTexts: 1).isEmpty)
    #expect(!fit.violations(in: size, minimumTexts: 2).isEmpty)
    let cut = try WidgetTextLayout.read(
      Text("This text must be truncated").lineLimit(1), size: size)
    #expect(!cut.truncated.isEmpty)
  }

  @Test func detectsTouchingAndOverflow() {
    let size = CGSize(width: 50, height: 48)
    let left = WidgetTextLayout.Line(text: 0, bounds: CGRect(x: 10, y: 10, width: 20, height: 10))
    for (offset, fails) in [(29.0, true), (30, true), (31, true), (32, false), (43, true)] {
      let right = WidgetTextLayout.Line(
        text: 1, bounds: CGRect(x: offset, y: 10, width: 8, height: 10))
      let reading = WidgetTextLayout.Reading(lines: [left, right], truncated: [])
      #expect(reading.violations(in: size, minimumTexts: 2).isEmpty == !fails, "x = \(offset)")
    }
    let below = WidgetTextLayout.Line(text: 1, bounds: CGRect(x: 10, y: 20, width: 8, height: 10))
    let reading = WidgetTextLayout.Reading(lines: [left, below], truncated: [])
    #expect(!reading.violations(in: size, minimumTexts: 2).isEmpty)
    // Two lines of one text, as in a wrapped "Not logged".
    for (top, fails) in [(18.0, true), (20, true), (21, false)] {
      let second = WidgetTextLayout.Line(
        text: 0, bounds: CGRect(x: 10, y: top, width: 20, height: 10))
      let wrapped = WidgetTextLayout.Reading(lines: [left, second], truncated: [])
      #expect(wrapped.violations(in: size, minimumTexts: 1).isEmpty == !fails, "y = \(top)")
    }
  }

  @Test func detectsCollidingMarksOnTheDayLine() {
    let size = CGSize(width: 100, height: 40)
    func collisions(_ first: String, _ second: String, at offset: CGFloat) -> Bool {
      let marks = [(first, 10.0), (second, 10 + offset)].map { name, left in
        WidgetTextLayout.Mark(
          kind: .mark, bounds: CGRect(x: left, y: 10, width: 16, height: 16), element: name)
      }
      return !WidgetTextLayout.Reading(lines: [], truncated: [], marks: marks)
        .violations(in: size, minimumTexts: 0).isEmpty
    }
    // Neighbors in a lane join below 0.9 of a chip (widgets §4), so they may share a tenth.
    #expect(collisions("feed entry", "feed entry", at: 12))
    #expect(!collisions("feed entry", "feed entry", at: 14.5))
    for other in ["axis", "now", "session", "estimate", "diaper entry"] {
      #expect(collisions("feed entry", other, at: 0), "\(other)")
    }
    #expect(collisions("session entry", "now", at: 0))
    #expect(!collisions("session", "now", at: 0))
    #expect(collisions("feed entry", "session entry", at: 6))
    #expect(!collisions("feed entry", "session entry", at: 9))
  }

  @Test func detectsAnAxisWithoutItsLine() throws {
    #if DEBUG
      for (ink, clear) in [(Color.black, true), (.clear, false)] {
        let ticks = HStack(spacing: 4) {
          ForEach(0..<10, id: \.self) { _ in Color.black.frame(width: 1, height: 5) }
        }
        let reading = try WidgetTextLayout.read(
          ink.frame(width: 80, height: 2).frame(height: 5).overlay(alignment: .leading) { ticks }
            .widgetLayoutMark(.mark, "axis"), size: CGSize(width: 100, height: 20))
        #expect(reading.plotFailures.isEmpty == clear)
      }
    #endif
  }

  @Test func detectsCrossingAMarkedContainer() throws {
    #if DEBUG
      let size = CGSize(width: 100, height: 48)
      for leading in [0.0, 28.0] {
        let face = Text("Full value").fixedSize().padding(.leading, leading)
          .frame(width: 24, height: 25, alignment: .leading).clipped().widgetLayoutMark(.container)
        let reading = try WidgetTextLayout.read(
          face.frame(maxWidth: .infinity, alignment: .leading), size: size)
        #expect(reading.marks.count == 1)
        #expect(
          reading.violations(in: size, minimumTexts: 1).contains { $0.contains("leaves container") }
        )
      }
    #endif
  }

  /// The Practice capsule beside the day line, and text over what the line draws.
  @Test func detectsAnythingOnTheDayLine() throws {
    #if DEBUG
      let size = CGSize(width: 200, height: 40)
      let line = Circle().frame(width: 16, height: 16).widgetLayoutMark(.mark)
        .frame(width: 100, height: 40, alignment: .leading).widgetLayoutMark(.region)
      let capsule = Text("Practice").padding(.horizontal, 6).widgetLayoutMark(.container)
      for (spacing, clear) in [(8.0, true), (1, false), (-20, false)] {
        let reading = try WidgetTextLayout.read(
          HStack(spacing: spacing) {
            capsule.fixedSize()
            line
          }, size: size)
        let violations = reading.violations(in: size, minimumTexts: 1)
        #expect(violations.isEmpty == clear, "\(spacing): \(violations)")
      }
      let over = try WidgetTextLayout.read(
        ZStack(alignment: .leading) {
          line
          Text("12m")
        }, size: size)
      let violations = over.violations(in: size, minimumTexts: 1)
      #expect(violations.contains { $0.contains("touches region") })
      #expect(violations.contains { $0.contains("touches mark") })
      // Inside the line too: a chip's count may not touch the axis.
      for (offset, clear) in [(0.0, false), (12, true)] {
        let count = try WidgetTextLayout.read(
          ZStack {
            Color.clear.frame(width: 100, height: 5).widgetLayoutMark(.mark, "axis")
            Text("12").font(.system(size: 9)).offset(y: offset)
          }
          .frame(width: 100, height: 40).widgetLayoutMark(.region), size: size)
        let violations = count.violations(in: size, minimumTexts: 1)
        #expect(!violations.contains { $0.contains("touches mark") } == clear, "\(violations)")
      }
    #endif
  }

  #if DEBUG
    private struct HourLabels: View {
      let shift: CGFloat
      var second: CGFloat = 0
      @Environment(\.recordWidgetPlot) private var record

      var body: some View {
        Canvas { context, _ in
          for (text, center, lift) in [("6 AM", 30.0, 0), ("now", 90, second)] {
            context.draw(
              Text(text).font(.system(size: 11)), at: CGPoint(x: center, y: 33.5 + shift - lift))
          }
          record?(
            .init(
              band: CGRect(x: 0, y: 27, width: 120, height: 13), now: 75...105, hours: [10...50]))
        }
        .widgetLayoutMark(.plot)
      }
    }

    @Test func detectsHourLabelsOutsideTheirBand() throws {
      for (shift, clear) in [(0.0, true), (-4, false), (4, false)] {
        let reading = try WidgetTextLayout.read(
          HourLabels(shift: shift), size: CGSize(width: 120, height: 40), scale: 3)
        #expect(reading.plot.count == 2)
        #expect(reading.plotFailures.isEmpty == clear, "\(shift): \(reading.plotFailures)")
      }
      let uneven = try WidgetTextLayout.read(
        HourLabels(shift: 1, second: 2), size: CGSize(width: 120, height: 40), scale: 3)
      #expect(uneven.plotFailures.contains { $0.contains("different lines") })
    }
  #endif

  @Test func detectsTextBelowNinePoints() throws {
    let size = CGSize(width: 60, height: 30)
    for (points, small) in [(9.0, false), (8.5, true)] {
      let reading = try WidgetTextLayout.read(
        Text("12m").font(.system(size: points, design: .rounded)), size: size)
      let violations = reading.violations(in: size, minimumTexts: 1)
      #expect(violations.isEmpty != small, "\(violations)")
    }
  }

  @Test func detectsMissingTouchingAndOverflowingGlyphs() throws {
    #if DEBUG
      let size = CGSize(width: 48, height: 24)
      let glyph = Circle().frame(width: 20, height: 20).widgetLayoutMark(.obstacle)
      let present = try WidgetTextLayout.read(glyph, size: size, checksGlyphInk: true)
      #expect(present.violations(in: size, minimumTexts: 0, expectsGlyph: true).isEmpty)
      let blank = Color.clear.frame(width: 20, height: 20).widgetLayoutMark(.obstacle)
      let missing = try WidgetTextLayout.read(blank, size: size, checksGlyphInk: true)
      #expect(
        missing.violations(in: size, minimumTexts: 0, expectsGlyph: true).contains(
          "Missing glyph ink"))
      let overlap = try WidgetTextLayout.read(
        HStack(spacing: 0) {
          glyph
          glyph
          glyph
        }, size: size)
      let violations = overlap.violations(in: size, minimumTexts: 0)
      #expect(violations.contains { $0.contains("invalid in") })
      #expect(violations.contains { $0.contains("touches") })
    #endif
  }
}
