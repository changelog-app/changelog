import Core
import SwiftUI

/// The large value, the key and the chart.
struct TrendsSummary: View {
  @Binding var navigation: TrendsNavigation
  let trends: Trends
  let period: TrendsPeriod
  let day: Date?
  let now: Date
  let text: TrendsText

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  private typealias Size = Pebble.Size.Trends
  private var category: TrendsCategory { navigation.category }
  private var field: TrendsGrowthField { navigation.growthField }
  private var stacked: Bool { typeSize.isAccessibilitySize }

  var body: some View {
    let values = trends.values(in: period)
    let readings = category == .growth ? trends.readings(field, in: period) : []
    let headline = headline(values, latest: readings.last)
    let spoken = self.headline(values, latest: readings.last, spoken: true)
    VStack(spacing: 0) {
      Text(headline.value).font(Pebble.TypeStyle.trendsValue)
        .lineLimit(stacked ? nil : 1)
        .minimumScaleFactor(0.6)
        .accessibilityLabel(spoken.value)
      Text(headline.detail).font(Pebble.TypeStyle.trendsLabel)
        .foregroundStyle(palette.textSecondary)
    }
    .multilineTextAlignment(.center)
    .padding(.horizontal, Pebble.Spacing.readingInset)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity)
    .background(palette.surfaceRecessed)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("trendsHeadline")
    VStack(alignment: .leading, spacing: 0) {
      key(values)
        .frame(
          maxWidth: .infinity, minHeight: Size.keyHeight, alignment: stacked ? .leading : .center)
      if category == .growth ? readings.isEmpty : values.entryCount(category) == 0 {
        empty
      } else {
        chart(readings, headline: spoken.value)
        footnote(values)
      }
    }
    .padding(.horizontal, Pebble.Spacing.readingInset)
  }

  private func headline(
    _ values: TrendsValues, latest: TrendsReading?, spoken: Bool = false
  ) -> (value: String, detail: String) {
    text.headline(
      category, values: values, latest: latest, field: field,
      range: text.range(period, now: now), spoken: spoken)
  }

  @ViewBuilder private func key(_ values: TrendsValues) -> some View {
    if category == .growth {
      TrendsTabs(
        items: TrendsGrowthField.allCases, selection: field, title: \.title, spread: false
      ) { navigation.growthField = $0 }
    } else if category != .pumping, values.entryCount(category) > 0 {
      let layout =
        stacked
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
        : AnyLayout(HStackLayout(spacing: 20))
      layout {
        ForEach(legend(values), id: \.name) { part in
          HStack(spacing: 6) {
            TrendsMark(style: part.style).frame(width: Size.swatch, height: Size.swatch)
            Text(part.name).font(Pebble.TypeStyle.meta).foregroundStyle(palette.textSecondary)
          }
        }
      }
      // The chart speaks each part by name.
      .accessibilityHidden(true)
    } else {
      Color.clear.frame(height: 0)
    }
  }

  private func legend(_ values: TrendsValues) -> [TrendsColumn.Part] {
    let parts = TrendsColumn.parts(category, values: values, text: text)
      .filter { $0.name != "Unknown" || $0.value > 0 }
    return category == .diapers ? [parts[0], parts[2], parts[1]] : parts
  }

  private func footnote(_ values: TrendsValues) -> some View {
    let note = text.footnote(category, values: values, logStart: trends.logStart, period: period)
    return Text(note ?? " ")
      .font(Pebble.TypeStyle.meta)
      .foregroundStyle(palette.textSecondary)
      .frame(minHeight: Size.footnoteHeight, alignment: .top)
      .accessibilityHidden(note == nil)
      .accessibilityIdentifier("trendsFootnote")
  }

  private var empty: some View {
    let start = trends.logStart.flatMap { period.end <= $0 ? $0 : nil }
    return VStack(alignment: .leading, spacing: 12) {
      Text(start.map(text.logStart) ?? "Nothing to show for \(text.range(period, now: now))")
        .font(Pebble.TypeStyle.meta)
        .foregroundStyle(palette.textSecondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
      if let start {
        Button("Go to first \(period.span.rawValue)") {
          navigation.show(start, now: now, calendar: text.calendar)
        }
        .buttonStyle(TrendsLinkStyle())
      }
    }
    .frame(
      minHeight: Size.plotHeight + Size.dayLabelHeight + Size.footnoteHeight, alignment: .top)
  }

  private func chart(_ readings: [TrendsReading], headline: String) -> some View {
    let columns = period.days.enumerated().map { index, day in
      TrendsColumn(
        id: index,
        parts: TrendsColumn.parts(category, values: trends.values(on: day), text: text))
    }
    let points = readings.compactMap(point)
    let scale =
      category == .growth
      ? (showsPounds ? TrendsScale.pounds : TrendsScale.line)(points.map(\.value))
      : TrendsScale.columns(columns.map(\.total).max() ?? 0, whole: category == .diapers)
    return TrendsChart(
      period: period, columns: category == .growth ? [] : columns, points: points, scale: scale,
      showsPounds: showsPounds, selected: day.flatMap(period.days.firstIndex(of:)), text: text
    ) { index in
      let tapped = period.days[index]
      navigation.select(tapped == day ? nil : tapped, now: now, calendar: text.calendar)
    }
    .padding(.top, 6)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(category == .growth ? field.title : category.title) by day")
    .accessibilityValue(day.map(spoken) ?? "All days. \(headline)")
    .accessibilityAdjustableAction { direction in
      step(direction == .increment ? 1 : -1)
    }
    .accessibilityActions {
      Button("Next day") { step(1) }
      Button("Previous day") { step(-1) }
      if day != nil {
        Button("All days") { navigation.select(nil, now: now, calendar: text.calendar) }
      }
    }
    .accessibilityIdentifier("trendsPlot")
  }

  private var showsPounds: Bool {
    category == .growth && field == .weight && text.growthUnits == .imperial
  }

  /// At its time of day: two readings on one day stay in order.
  private func point(_ reading: TrendsReading) -> TrendsChart.Point? {
    let value = text.value(reading.quantity)
    guard value > 0, value.isFinite,
      let index = period.days.lastIndex(where: { $0 <= reading.date })
    else { return nil }
    let start = period.days[index]
    let end = index + 1 < period.days.count ? period.days[index + 1] : period.end
    let part = reading.date.timeIntervalSince(start) / end.timeIntervalSince(start)
    return TrendsChart.Point(id: reading.id, position: Double(index) + part, value: value)
  }

  private func spoken(_ day: Date) -> String {
    text.spokenDay(
      day, category: category, values: trends.values(on: day),
      growth: (field, category == .growth ? trends.readings(field, on: day) : []),
      beforeFirstEntry: trends.isBeforeLog(day))
  }

  private func step(_ count: Int) {
    navigation.step(by: count, now: now, calendar: text.calendar)
  }
}
