import Core
import SwiftUI

struct NursingStretchSection: View {
  let split: NursingSplit
  @Environment(\.calendar) private var calendar
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    let lines = FeedText.nursingSplitLines(split)
    VStack(alignment: .leading, spacing: 8) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Both sides · \(lines.duration)").font(.headline)
        NursingSplitDetail(split: split)
          .font(.subheadline)
          .foregroundStyle(palette.textSecondary)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .pebbleRecessed(radius: Pebble.Radius.strip)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(lines.spoken)
      .accessibilityIdentifier("nursingSplitEditor")

      ForEach(split.stretches.indices, id: \.self) { index in
        stretchRow(split.stretches[index])
          .accessibilityIdentifier("nursingStretch-\(index)")
          .padding(.horizontal, 14)
      }
    }
  }

  private func stretchRow(_ stretch: NursingStretch) -> some View {
    let side = stretch.side == .left ? String(localized: "Left") : String(localized: "Right")
    let acrossMidnight = !calendar.isDate(stretch.start, inSameDayAs: stretch.end)
    let style = Date.FormatStyle(
      date: acrossMidnight ? .abbreviated : .omitted,
      time: stretch.seconds < 60 ? .standard : .shortened)
    let start = stretch.start.formatted(style)
    let end = stretch.end.formatted(style)
    let duration =
      stretch.seconds < 60
      ? String(localized: "\(Int(stretch.seconds)) sec")
      : FeedText.pastDuration(seconds: stretch.seconds)
    let spoken = FeedText.pastDuration(seconds: stretch.seconds, spoken: true)
    let detail = Text("\(side) · \(duration)").font(.subheadline.weight(.semibold))
    let times = Text("\(start) – \(end)").font(.subheadline)
      .foregroundStyle(palette.textSecondary)
    return Group {
      if typeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 4) {
          detail
          times
        }
      } else {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          times
          Spacer(minLength: 0)
          detail
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("\(side), \(start) to \(end), \(spoken)."))
  }
}
