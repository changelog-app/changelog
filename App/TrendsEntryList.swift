import Core
import SwiftUI

/// The entries behind the chart, newest first. Belongs in a lazy stack.
struct TrendsEntryList: View {
  let trends: Trends
  let category: TrendsCategory
  let days: [Date]
  /// Off for Growth, which has the date in its rows, and for a chosen day.
  let showsDays: Bool
  let text: TrendsText
  let enabled: Bool
  let edit: (TimelineEntry) -> Void

  @Environment(\.pebblePalette) private var palette

  var body: some View {
    ForEach(days.reversed(), id: \.self) { day in
      let entries = trends.entries(category, on: day)
      if showsDays, !entries.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          Text(text.day(day)).font(Pebble.TypeStyle.cardTitle)
          Text(text.summary(category, values: trends.values(on: day)))
            .font(Pebble.TypeStyle.meta)
            .foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Pebble.Spacing.readingInset)
        .padding(.top, 12)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("trendsDay")
      }
      ForEach(entries) { entry in
        Button {
          edit(entry)
        } label: {
          TrendsEntryRow(
            row: text.row(entry),
            stamp: category == .growth
              ? text.shortDate(entry.value.date) : text.time(entry.value.date))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the entry")
        .accessibilityIdentifier("trendsRow")
        .disabled(!enabled)
      }
    }
  }
}

private struct TrendsEntryRow: View {
  let row: TrendsText.Row
  let stamp: String

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .subheadline) private var timeWidth = Pebble.Size.Trends.timeWidth

  var body: some View {
    let stacked = typeSize.isAccessibilitySize
    let time = Text(stamp).font(Pebble.TypeStyle.meta.monospacedDigit())
      .foregroundStyle(palette.textSecondary)
    HStack(spacing: Pebble.Spacing.rowChipToText) {
      if !stacked { time.frame(width: timeWidth, alignment: .leading) }
      VStack(alignment: .leading, spacing: 2) {
        Text(row.title).font(Pebble.TypeStyle.trendsRow)
        if let detail = row.detail {
          Text(detail).font(Pebble.TypeStyle.meta).foregroundStyle(palette.textSecondary)
        }
        if stacked { time }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: "chevron.right")
        .font(Pebble.TypeStyle.meta)
        .foregroundStyle(palette.logButtonGlyph)
    }
    .padding(.horizontal, Pebble.Spacing.readingInset)
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, minHeight: Pebble.Size.rowMinHeightTimeline)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(row.spoken)
    .accessibilityValue(stamp)
  }
}
