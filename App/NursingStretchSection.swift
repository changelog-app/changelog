import Core
import SwiftUI

struct NursingStretchSection: View {
  let split: NursingSplit
  @Environment(\.calendar) private var calendar
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    let lines = FeedText.nursingSplitLines(split)
    Section {
      VStack(alignment: .leading, spacing: 4) {
        Text(lines.title).font(.headline)
        NursingSplitDetail(split: split)
          .font(.subheadline)
          .foregroundStyle(palette.textSecondary)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(lines.spoken)
      .accessibilityIdentifier("nursingSplitEditor")
      .listRowBackground(palette.surfaceRecessed)

      ForEach(split.stretches.indices, id: \.self) { index in
        stretchRow(split.stretches[index])
          .accessibilityIdentifier("nursingStretch-\(index)")
          .listRowBackground(Color.clear)
      }
    }
    .listSectionSeparator(.hidden)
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
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
    return layout {
      Text("\(side), \(duration)").font(.subheadline.weight(.semibold))
      Text("\(start) to \(end)")
        .font(.subheadline)
        .foregroundStyle(palette.textSecondary)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("\(side), \(start) to \(end), \(spoken)."))
  }
}
