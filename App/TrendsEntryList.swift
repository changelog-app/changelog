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
              ? text.shortDate(entry.value.date) : text.time(entry.value.date),
            longStamp: text.longDate(entry.value.date))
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
  let longStamp: String

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .subheadline) private var timeWidth = Pebble.Size.Trends.timeWidth
  @ScaledMetric(relativeTo: .subheadline) private var dateWidth = Pebble.Size.Trends.rowDateWidth

  var body: some View {
    if row.measurements.isEmpty {
      care.accessibilityValue(stamp)
    } else {
      growth
    }
  }

  private var chevron: some View {
    Image(systemName: "chevron.right")
      .font(Pebble.TypeStyle.meta)
      .foregroundStyle(palette.logButtonGlyph)
  }

  /// Each reading on its own line, its percentile beside it. The date is part of the label.
  private var growth: some View {
    let stacked = typeSize.isAccessibilitySize
    let layout =
      stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(
        HStackLayout(alignment: .firstTextBaseline, spacing: Pebble.Spacing.rowChipToText))
    return HStack(
      alignment: stacked ? .top : .center, spacing: Pebble.Spacing.rowChipToText
    ) {
      layout {
        Text(stacked ? longStamp : stamp).font(Pebble.TypeStyle.meta.monospacedDigit())
          .foregroundStyle(palette.textSecondary)
          .frame(width: stacked ? nil : dateWidth, alignment: .leading)
        VStack(alignment: .leading, spacing: stacked ? 12 : 4) {
          ForEach(row.measurements, id: \.title) { line in
            measurement(line, stacked: stacked)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      chevron.padding(.top, stacked ? 8 : 0)
    }
    .modifier(TrendsRowFrame(spoken: row.spoken))
  }

  @ViewBuilder private func measurement(_ line: TrendsMeasurement, stacked: Bool) -> some View {
    let title = Text(line.title).font(Pebble.TypeStyle.trendsRow)
    let percentile = line.percentile.map {
      Text($0).font(Pebble.TypeStyle.meta).foregroundStyle(palette.textSecondary)
    }
    let below = VStack(alignment: .leading, spacing: 0) {
      title
      percentile
    }
    if stacked {
      below
    } else {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          title.fixedSize()
          Spacer(minLength: 6)
          percentile?.fixedSize()
        }
        below
      }
    }
  }

  private var care: some View {
    let stacked = typeSize.isAccessibilitySize
    let time = Text(stamp).font(Pebble.TypeStyle.meta.monospacedDigit())
      .foregroundStyle(palette.textSecondary)
    return HStack(spacing: Pebble.Spacing.rowChipToText) {
      if !stacked { time.frame(width: timeWidth, alignment: .leading) }
      VStack(alignment: .leading, spacing: 2) {
        Text(row.title).font(Pebble.TypeStyle.trendsRow)
        if let detail = row.detail {
          Text(detail).font(Pebble.TypeStyle.meta).foregroundStyle(palette.textSecondary)
        }
        if stacked { time }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      chevron
    }
    .modifier(TrendsRowFrame(spoken: row.spoken))
  }
}

private struct TrendsRowFrame: ViewModifier {
  let spoken: String

  func body(content: Content) -> some View {
    content
      .padding(.horizontal, Pebble.Spacing.readingInset)
      .padding(.vertical, 4)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.rowMinHeightTimeline)
      .contentShape(Rectangle())
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(spoken)
  }
}
