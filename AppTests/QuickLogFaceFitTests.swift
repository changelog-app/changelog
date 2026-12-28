import Core
import SwiftUI
import Testing
import UIKit

@MainActor
struct QuickLogFaceFitTests {
  private typealias Key = (tile: QuickLogWidgetLayout.Tile, stopped: Bool)

  @MainActor
  private struct KeySize {
    let regular: CGSize
    var compact: CGSize?

    func fits(_ room: CGSize) -> Bool {
      let size = regular.height <= room.height ? regular : compact ?? regular
      return size.height <= room.height
        && size.width * QuickLogFace.labelMinimumScale <= room.width
    }
  }

  private let gap = Pebble.Widget.buttonGap
  private let inset = Pebble.Widget.tight
  private let now = Date(timeIntervalSinceReferenceDate: 0)

  @Test(arguments: WidgetSizes.phones, [false, true])
  func mediumLabelsFitEveryPhone(_ phone: WidgetPhone, bold: Bool) {
    #expect(QuickLogFace.labelMinimumScale >= 0.65)
    let content = CGSize(width: phone.medium.content[0], height: phone.medium.content[1])
    for textSize: DynamicTypeSize in [.large, .xLarge, .xxLarge] {
      let idle = idleSizes(textSize, bold: bold)
      let modes = modeHeights(content.width, textSize, bold: bold)
      for minutes in [12, 12 * 60 + 59] {
        let stop = stopSize(minutes, textSize, bold: bold)
        for rows in layouts() {
          let hasStop = rows.joined().contains(where: \.stopped)
          for modeHeight in hasStop ? [0] : modes {
            let room = CGSize(width: content.width, height: content.height - modeHeight)
            let context = "\(phone.screen), \(textSize), bold \(bold), \(minutes) min"
            check(rows, room: room, idle: idle, stop: stop, context: context)
          }
        }
      }
      // The fixed glyph in the Stop heading never needs to shrink, even in a three-key row.
      let tightestWidth = (content.width - 2 * gap) / 3 - 2 * inset
      #expect(stopSize(12, textSize, bold: bold).regular.width <= tightestWidth)
    }
  }

  private func check(
    _ rows: [[Key]], room: CGSize, idle: [QuickLogWidgetLayout.Tile: KeySize], stop: KeySize,
    context: String
  ) {
    let rowHeight = (room.height - gap * CGFloat(rows.count - 1)) / CGFloat(rows.count)
    for row in rows {
      let keyWidth = (room.width - gap * CGFloat(row.count - 1)) / CGFloat(row.count)
      let keyRoom = CGSize(width: keyWidth - 2 * inset, height: rowHeight)
      for key in row {
        guard let label = key.stopped ? stop : idle[key.tile] else {
          Issue.record("No size for \(key.tile)")
          continue
        }
        #expect(label.fits(keyRoom), "\(context), \(key), \(keyRoom): \(label)")
      }
    }
  }

  private func modeHeights(_ width: CGFloat, _ size: DynamicTypeSize, bold: Bool) -> [CGFloat] {
    let modes: [CareWidgetContent] = [.emptyDemo, .demoMode, .unavailable, .practiceUnavailable]
    return [0]
      + modes.map { content in
        let face = QuickLogFace(content: content, now: now, family: .systemMedium, palette: .light)
        let label = measure(face.modeLabel, size, bold: bold)
        #expect(label.width <= width)
        return label.height + gap
      }
  }

  private func layouts() -> [[[Key]]] {
    let choices: [QuickLogWidgetLayout.Tile] = [.wet, .bottle, .nursing, .pump, .dirty]
    let picks =
      (2...5).map { Array(choices.prefix($0)) }
      + [[.bottle, .mixed, .nursing, .pump], [.wet, .dirty, .mixed, .nursing, .pump]]
    return picks.flatMap { pick -> [[[Key]]] in
      let slots =
        pick.map { QuickLogWidgetLayout.Slot.action($0) }
        + Array(repeating: .off, count: 5 - pick.count)
      return [(false, false), (true, false), (false, true), (true, true)].map { nursing, pumping in
        QuickLogFace.layout(
          LogButtonPreferences(), slots: slots, small: false, nursing: nursing, pumping: pumping,
          hidden: false
        )
        .map { row in
          row.map { tile in
            (tile, tile == .nursing && nursing || tile == .pump && pumping)
          }
        }
      }
    }
  }

  private func idleSizes(
    _ size: DynamicTypeSize, bold: Bool
  ) -> [QuickLogWidgetLayout.Tile: KeySize] {
    let keys: [QuickLogWidgetLayout.Tile: (title: String, glyph: String)] = [
      .wet: ("Wet", "glyph-wet"), .dirty: ("Dirty", "glyph-dirty"),
      .mixed: ("Mixed", "glyph-mixed"),
      .bottle: ("Bottle", "glyph-bottle"), .nursing: ("Nursing", "glyph-nurse"),
      .pump: ("Pump", "glyph-pump"),
    ]
    return Dictionary(
      uniqueKeysWithValues: keys.map { tile, copy in
        let regular = QuickLogFace.mediumIdleLabel(
          copy.title, glyph: CareGlyph(name: copy.glyph, size: Pebble.QuickLogWidget.mediumGlyph),
          compact: false)
        let compact = QuickLogFace.mediumIdleLabel(
          copy.title, glyph: CareGlyph(name: copy.glyph, size: QuickLogFace.compactIdleGlyph),
          compact: true)
        return (
          tile,
          KeySize(
            regular: measure(regular, size, bold: bold), compact: measure(compact, size, bold: bold)
          )
        )
      })
  }

  private func stopSize(_ minutes: Int, _ size: DynamicTypeSize, bold: Bool) -> KeySize {
    let label = QuickLogFace.mediumStopLabel(
      MinuteText.elapsed(now - Double(minutes * 60), now: now),
      glyph: CareGlyph(name: "glyph-nurse", size: Pebble.QuickLogWidget.mediumGlyph))
    return KeySize(regular: measure(label, size, bold: bold))
  }

  private func measure(_ label: some View, _ size: DynamicTypeSize, bold: Bool) -> CGSize {
    UIHostingController(
      rootView: label.fontDesign(.rounded).monospacedDigit().lineLimit(1)
        .dynamicTypeSize(size).environment(\.legibilityWeight, bold ? .bold : .regular)
    ).sizeThatFits(in: CGSize(width: 1_000, height: 1_000))
  }
}
