import Core
import SwiftUI
import WidgetKit

/// The Large day line's totals, bled to the widget edges. A privacy placeholder keeps its shape but
/// not its speech (#626).
struct CareTotalsStrip: View {
  private typealias Grid = Pebble.Widget
  let totals: WidgetSnapshot.Totals
  let unit: VolumeUnit
  let palette: PebblePalette
  let margins: EdgeInsets
  let speech: String
  let hidden: Bool

  @Environment(\.widgetRenderingMode) private var mode
  @Environment(\.colorSchemeContrast) private var contrast
  @ScaledMetric(relativeTo: .title3) private var counterSize = Grid.counter.number
  @ScaledMetric(relativeTo: .caption2) private var unitPoints: CGFloat = 11

  var body: some View {
    let bottle = Volume(value: totals.bottleTotal, unit: .milliliters).formattedValue(in: unit)
    HStack(spacing: Grid.counter.columnGap) {
      counter("glyph-nurse", "\(totals.feeds)", "feeds")
      counter("glyph-bottle", bottle, unit.displayName)
      counter("glyph-wet", "\(totals.wet)", "wet")
      counter("glyph-dirty", "\(totals.dirty)", "dirty")
    }
    .padding(.vertical, Grid.counter.stripPadding)
    .widgetLayoutMark(.container)
    .background {
      Rectangle()
        .fill(mode == .accented ? Color.primary.opacity(0.16) : palette.surfaceRecessed)
        .border(contrast == .increased ? palette.estimateOutline(for: contrast) : .clear)
        .padding(.leading, -margins.leading)
        .padding(.trailing, -margins.trailing)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(hidden ? "" : speech)
    .accessibilitySortPriority(-1)
    .accessibilityHidden(hidden)
  }

  private func counter(_ glyph: String, _ number: String, _ caption: String) -> some View {
    HStack(spacing: Grid.counter.gap) {
      CareChip(glyph: glyph, size: Grid.counter.chip, palette: palette)
        .widgetLayoutMark(.obstacle, "\(glyph) total glyph")
      VStack(alignment: .leading, spacing: 0) {
        Text(number).font(.system(size: counterSize, weight: .bold, design: .rounded))
          .minimumScaleFactor(Pebble.Widget.minimumTextScale(0.45, points: counterSize))
          .widgetLayoutMark(.text, "\(glyph) total number")
        Text(caption).font(.caption2.weight(.medium)).foregroundStyle(palette.textSecondary)
          .minimumScaleFactor(Pebble.Widget.minimumTextScale(0.45, points: unitPoints))
          .widgetLayoutMark(.text, "\(glyph) total unit")
      }
      .lineLimit(1)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
