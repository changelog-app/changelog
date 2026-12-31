import Core
import SwiftUI
import UIKit

/// The words and numbers of the growth chart for one field and one period.
struct GrowthChartData {
  struct Reading: Equatable {
    let value: String
    let percentile: String?
  }

  struct DateLabel: Equatable {
    let text: String
    let frame: CGRect
  }

  static let ranks = ["25th", "50th", "75th"]

  let period: TrendsPeriod
  let points: [GrowthChartLayout.Point]
  let curves: [[GrowthChartLayout.Point]]
  /// The latest reading of each day that has one.
  let readings: [Int: Reading]
  /// The latest of the whole period.
  let latest: Reading?
  let hasStandards: Bool
  private let field: TrendsGrowthField
  private let text: TrendsText

  /// Curves go on for `margin` days beyond the period, to the edges of the screen.
  init(
    trends: Trends, period: TrendsPeriod, field: TrendsGrowthField, text: TrendsText, margin: Int
  ) {
    self.period = period
    self.field = field
    self.text = text
    var points: [GrowthChartLayout.Point] = []
    var readings: [Int: Reading] = [:]
    var eligible = false
    for (index, day) in period.days.enumerated() {
      let next = index + 1 < period.days.count ? period.days[index + 1] : period.end
      for reading in trends.readings(field, on: day) {
        let value = text.value(reading.quantity)
        guard value > 0, value.isFinite else { continue }
        // At its time of day: two readings on one day stay in order.
        let part = reading.date.timeIntervalSince(day) / next.timeIntervalSince(day)
        points.append(.init(position: Double(index) + min(max(part, 0), 0.999), value: value))
        let percentile = text.percentile(reading.id, field)
        eligible = eligible || percentile != nil
        readings[index] = Reading(value: text.reading(reading.quantity), percentile: percentile)
      }
    }
    self.points = points
    self.readings = readings
    latest = readings.max { $0.key < $1.key }?.value
    hasStandards = period.days.contains {
      text.hasPercentiles(trends.entries(.growth, on: $0))
    }
    curves =
      eligible ? Self.curves(period: period, field: field, text: text, margin: margin) : []
  }

  /// How many days the screen shows beyond the period.
  static func margin(width: CGFloat, days: Int) -> Int {
    let day = GrowthChartLayout.dayWidth(width, days: days)
    return Int((Pebble.Size.Trends.growthInset / day).rounded(.up)) + 1
  }

  private static func curves(
    period: TrendsPeriod, field: TrendsGrowthField, text: TrendsText, margin: Int
  ) -> [[GrowthChartLayout.Point]] {
    guard let percentiles = text.percentiles else { return [] }
    let count = period.days.count
    func lines(_ index: Int) -> [Double]? {
      let day =
        period.days.indices.contains(index)
        ? period.days[index]
        : text.calendar.date(byAdding: .day, value: index, to: period.start)
      return day.flatMap { percentiles.lines(field, on: $0) }
    }
    let known = (-margin..<count + margin).compactMap { index in lines(index).map { (index, $0) } }
    // A screen has fewer points than two years have days.
    let step = max(1, known.count / 180)
    let kept = known.enumerated().filter {
      $0.offset % step == 0 || $0.offset == known.count - 1
    }
    return (0..<3).map { line in
      kept.map { offset, day in
        // Each day's value stands at noon. The ends of the table reach the edges of their day.
        let shift = offset == 0 ? 0 : offset == known.count - 1 ? 1 : 0.5
        let quantity: TrendsReading.Quantity =
          field == .weight
          ? .weight(Weight(value: day.1[line], unit: .kilograms))
          : .length(Length(value: day.1[line], unit: .centimeters))
        return .init(position: Double(day.0) + shift, value: text.value(quantity))
      }
    }
  }

  // MARK: Labels

  var usesPounds: Bool { field == .weight && text.growthUnits == .imperial }

  func scaleLabel(_ value: Double) -> String {
    guard !usesPounds else { return text.tick(value) }
    let number = value.formatted(
      .number.precision(.fractionLength(0...2)).locale(text.locale))
    let unit =
      switch (text.growthUnits, field) {
      case (.metric, .weight): "kg"
      case (.metric, _): "cm"
      case (.imperial, _): "in"
      }
    return "\(number) \(unit)"
  }

  func input(
    width: CGFloat, height: CGFloat, fonts: GrowthChartFonts, grows: Bool = false
  ) -> GrowthChartLayout.Input {
    let shown = Array(readings.values)
    let values = shown.map { fonts.size($0.value, fonts.value) }
    let details = shown.compactMap { $0.percentile.map { fonts.size($0, fonts.detail) } }
    let line = fonts.detail.lineHeight.rounded(.up)
    return GrowthChartLayout.Input(
      width: width, height: height, grows: grows, days: period.days.count, points: points,
      curves: curves, pounds: usesPounds,
      label: { fonts.size(scaleLabel($0), fonts.label) },
      reading: CGSize(
        width: (values + details).map(\.width).max() ?? 0,
        height: fonts.value.lineHeight.rounded(.up) + line * (details.isEmpty ? 1 : 2)),
      ranks: curves.isEmpty ? [] : Self.ranks.map { fonts.size($0, fonts.label) },
      credit: hasStandards ? fonts.size(PercentileText.source, fonts.label) : nil)
  }

  /// Below the chart. Today and the ends come first, others only where they fit.
  func dates(now: Date, layout: GrowthChartLayout, fonts: GrowthChartFonts) -> [DateLabel] {
    let today = period.days.firstIndex { text.calendar.isDate($0, inSameDayAs: now) }
    var labels: [(day: Int, text: String)]
    switch period.span {
    case .allTime:
      labels = text.timeLabels(
        period, width: layout.width - 2 * Pebble.Size.Trends.growthInset,
        labelWidth: fonts.size("Aug 8", fonts.date).width
      ).map { ($0.day, $0.text) }
    case .week: labels = period.days.enumerated().map { ($0, text.weekday($1)) }
    case .month:
      labels = stride(from: 0, to: period.days.count, by: 7).map { index in
        let number = text.calendar.component(.day, from: period.days[index])
        return (index, number.formatted(.number.locale(text.locale)))
      }
    }
    if let today, period.span != .allTime {
      let cell = layout.x(1) - layout.x(0)
      if period.span == .month || fonts.size("Today", fonts.date).width + 4 <= cell {
        labels.removeAll { $0.day == today }
        labels.append((today, "Today"))
      }
    }
    let first = labels.map(\.day).min()
    let last = labels.map(\.day).max()
    let order = labels.enumerated().sorted { left, right in
      func rank(_ day: Int) -> Int { day == today ? 0 : day == first ? 1 : day == last ? 2 : 3 }
      return (rank(left.element.day), left.offset) < (rank(right.element.day), right.offset)
    }
    var placed: [DateLabel] = []
    for (_, label) in order {
      let size = fonts.size(label.text, fonts.date)
      let edge: CGFloat = 8
      let left = min(
        max(layout.x(Double(label.day) + 0.5) - size.width / 2, edge),
        layout.width - edge - size.width)
      let frame = CGRect(origin: CGPoint(x: left, y: 0), size: size)
      guard !placed.contains(where: { $0.frame.insetBy(dx: -6, dy: 0).intersects(frame) })
      else { continue }
      placed.append(DateLabel(text: label.text, frame: frame))
    }
    return placed.sorted { $0.frame.minX < $1.frame.minX }
  }
}

/// The fonts of the chart. The layout measures the same ones the screen shows.
struct GrowthChartFonts {
  private(set) var value: UIFont
  let detail: UIFont
  let label: UIFont
  let date: UIFont

  /// The chart stops growing with the text size before its words fill the screen.
  init(_ size: DynamicTypeSize, bold: Bool = false, compact: Bool = false) {
    func font(
      _ style: UIFont.TextStyle, _ weight: UIFont.Weight, upTo limit: DynamicTypeSize
    ) -> UIFont {
      let traits = UITraitCollection(
        preferredContentSizeCategory: UIContentSizeCategory(min(size, limit)))
      let points = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).pointSize
      let font = UIFont.systemFont(ofSize: points, weight: weight)
      return font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: points) }
        ?? font
    }
    let medium: UIFont.Weight = bold ? .bold : .medium
    value = font(compact ? .title2 : .title1, .heavy, upTo: .accessibility3)
    detail = font(compact ? .footnote : .callout, medium, upTo: .accessibility2)
    label = font(compact ? .caption1 : .footnote, medium, upTo: .accessibility2)
    date = font(compact ? .footnote : .subheadline, medium, upTo: .accessibility2)
  }

  /// A long value in pounds and ounces takes one line at every size.
  func fitting(_ values: [String], in width: CGFloat) -> Self {
    let room = width - 2 * Pebble.Spacing.readingInset
    let widest = values.map { size($0, value).width }.max() ?? 0
    guard widest > room else { return self }
    var fonts = self
    fonts.value = value.withSize((value.pointSize * room / widest).rounded(.down))
    return fonts
  }

  func size(_ text: String, _ font: UIFont) -> CGSize {
    let size = (text as NSString).size(withAttributes: [.font: font])
    return CGSize(width: size.width.rounded(.up) + 1, height: font.lineHeight.rounded(.up))
  }
}
