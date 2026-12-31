import Core
import SwiftUI

/// Where VoiceOver goes when the hint is gone.
enum TrendsFocus { case chart, range }

/// The measurement picker, the chart and what percentiles still need.
struct GrowthSummary: View {
  @Binding var navigation: TrendsNavigation
  let trends: Trends
  /// Changes with the log, not with the minute.
  let log: Int
  let period: TrendsPeriod
  let since: Date?
  let day: Date?
  let now: Date
  let text: TrendsText
  /// What the screen shows without scrolling and without the band for Stop nursing.
  let room: CGSize
  let hint: PercentileHint?
  let saveFailed: Bool
  let focus: AccessibilityFocusState<TrendsFocus?>.Binding
  let openHint: (BirthDetailField) -> Void
  let hideHint: () -> Void

  @State private var cache = GrowthChartCache()
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.legibilityWeight) private var weight
  private typealias Size = Pebble.Size.Trends
  private var field: TrendsGrowthField { navigation.growthField }
  private var fonts: GrowthChartFonts { GrowthChartFonts(typeSize, bold: weight == .bold) }

  var body: some View {
    let readings = trends.readings(field, in: period)
    TrendsTabs(
      items: TrendsGrowthField.allCases, selection: field, title: \.title, spread: false
    ) { navigation.growthField = $0 }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, Pebble.Spacing.screenMargin)
    if trends.firstMeasurement == nil {
      noMeasurements
    } else if readings.isEmpty {
      empty
      if showsStandards { credit(alignment: .center) }
    } else if room.width > 0 {
      chart(plan(band), latest: readings.last)
    }
    if let hint {
      PercentileHintRow(
        hint: hint, saveFailed: saveFailed, open: { openHint(hint.field) },
        hide: {
          hideHint()
          focus.wrappedValue = readings.isEmpty ? .range : .chart
        })
    } else {
      palette.separator.frame(height: 1)
    }
  }

  // MARK: Chart

  /// Calculated again on each draw: the day moves on while the log stays the same.
  private var band: WeightBand? {
    guard field == .weight, period.contains(now) else { return nil }
    return text.percentiles?.band(after: trends.weighings, now: now)
  }

  private func plan(_ band: WeightBand?) -> GrowthChartPlan {
    let key = GrowthChartPlan.Key(
      log: log, period: period, today: text.calendar.startOfDay(for: now), field: field,
      units: text.growthUnits, locale: text.locale,
      size: CGSize(width: room.width, height: plotHeight(noted: band != nil)),
      typeSize: typeSize, bold: weight == .bold, band: band)
    return cache.plan(key) { GrowthChartPlan(trends: trends, key: key, text: text) }
  }

  /// The first row still shows, as far as the screen allows.
  private func plotHeight(noted: Bool) -> CGFloat {
    guard !typeSize.isAccessibilitySize else { return Size.growthPlotLargeHeight }
    let above = 2 * Size.bandHeight + Pebble.Size.minTapTarget + topLabel
    let below =
      GrowthChartPlan.datesHeight(fonts) + Pebble.Size.rowMinHeightTimeline
      + (hint.map { PercentileHintRow.height($0, width: room.width, typeSize) } ?? 0)
      + (noted ? WeightBandNote.height(width: room.width, typeSize) : 0)
    let left = (room.height - above - below).rounded(.down)
    return min(max(left, Size.growthPlotMinHeight), Size.growthPlotHeight)
  }

  /// The highest scale label stands above the chart.
  private var topLabel: CGFloat {
    fonts.label.lineHeight.rounded(.up) + GrowthChartLayout.labelGap + 4
  }

  @ViewBuilder private func chart(_ plan: GrowthChartPlan, latest: TrendsReading?) -> some View {
    ZStack(alignment: .topLeading) {
      GrowthChart(
        plan: plan, selected: day.flatMap(period.days.firstIndex(of:))
      ) { index in
        let tapped = period.days[index]
        navigation.select(tapped == day ? nil : tapped, now: now, calendar: text.calendar)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("\(field.title) by day")
      .accessibilityValue(day.map(spoken) ?? spokenLatest(latest))
      .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
      .accessibilityActions {
        Button("Next day") { step(1) }
        Button("Previous day") { step(-1) }
        if day != nil {
          Button("All days") { navigation.select(nil, now: now, calendar: text.calendar) }
        }
      }
      .accessibilityFocused(focus, equals: .chart)
      .accessibilityIdentifier("trendsPlot")
      if let frame = plan.layout.credit {
        source(lines: !plan.data.curves.isEmpty)
          .font(Font(plan.fonts.label))
          .fixedSize()
          .frame(width: frame.width, height: frame.height, alignment: .trailing)
          .allowsHitTesting(false)
          .offset(x: frame.minX, y: frame.minY)
      }
    }
    .padding(.top, topLabel)
    if plan.data.hasStandards, plan.layout.credit == nil {
      credit(alignment: .trailing, lines: !plan.data.curves.isEmpty)
    }
    if plan.data.shade != nil { WeightBandNote() }
  }

  // MARK: Source

  private var showsStandards: Bool {
    period.days.contains { text.hasPercentiles(trends.entries(.growth, on: $0)) }
  }

  /// The one place that names the source of the percentiles, and speaks the three lines.
  private func source(lines: Bool) -> some View {
    Text(PercentileText.source)
      .foregroundStyle(palette.textSecondary)
      .accessibilityLabel(PercentileText.spokenKey(field, lines: lines))
      .accessibilityIdentifier("trendsStandards")
  }

  private func credit(alignment: Alignment, lines: Bool = false) -> some View {
    source(lines: lines)
      .font(Font(fonts.label))
      .frame(maxWidth: .infinity, alignment: alignment)
      .padding(.horizontal, Pebble.Spacing.readingInset)
      .padding(.bottom, 8)
  }

  // MARK: Nothing to draw

  private var noMeasurements: some View {
    VStack(spacing: 8) {
      Text("No measurements").font(Pebble.TypeStyle.trendsRange)
      Text("Tap + to add the first measurement.")
        .font(Pebble.TypeStyle.trendsLabel)
        .foregroundStyle(palette.textSecondary)
    }
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
    .padding(.horizontal, Pebble.Spacing.readingInset)
    .padding(.vertical, 56)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("trendsEmpty")
  }

  private var empty: some View {
    let start = trends.logStart.flatMap { period.end <= $0 ? $0 : nil }
    return VStack(spacing: 12) {
      Text(start.map(text.logStart) ?? "Nothing to show for \(text.range(period, now: now))")
        .font(Pebble.TypeStyle.meta)
        .foregroundStyle(palette.textSecondary)
        .multilineTextAlignment(.center)
        .accessibilityIdentifier("trendsEmpty")
      if let start {
        Button("Go to first \(period.span.rawValue)") {
          navigation.show(start, now: now, calendar: text.calendar)
        }
        .buttonStyle(TrendsLinkStyle())
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, Pebble.Spacing.readingInset)
    .padding(.vertical, 40)
  }

  // MARK: Spoken

  private func spokenLatest(_ latest: TrendsReading?) -> String {
    guard let latest else { return "All days" }
    let value = "\(field.title) \(text.reading(latest.quantity, spoken: true))"
    let words = [value, text.percentile(latest.id, field)].compactMap(\.self)
      .joined(separator: ", ")
    let parts = ["All days", text.longDate(latest.date), words, spokenGain(latest)]
    return parts.compactMap(\.self).joined(separator: ". ") + "."
  }

  private func spokenGain(_ reading: TrendsReading?) -> String? {
    guard field == .weight, let reading else { return nil }
    return trends.gain(of: reading.id).map { text.gain($0, now: now, spoken: true) }
  }

  private func spoken(_ day: Date) -> String {
    text.spokenDay(
      day, category: .growth, values: trends.values(on: day),
      growth: (field, trends.entries(.growth, on: day)),
      gain: spokenGain(trends.readings(field, on: day).last),
      beforeFirstEntry: trends.isBeforeLog(day))
  }

  private func step(_ count: Int) {
    navigation.step(by: count, now: now, calendar: text.calendar, since: since)
  }
}
