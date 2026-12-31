import Core
import Foundation

enum PercentileText {
  static let ageNote = "Age starts at birth, even for babies born early."
  static let source = "WHO growth standards"
  static let band = "Shaded: where the weight may be today. An estimate, not a weighing."
  /// Two sentences on two lines where one line has no room for both.
  static let bandLines = band.replacingOccurrences(of: "today. ", with: "today.\n")

  /// The CDC's file in the app. Read once, on the first use.
  static let table: GrowthTable? = Bundle.main.url(forResource: "who-by-day", withExtension: "csv")
    .flatMap { try? GrowthTable(csv: Data(contentsOf: $0)) }

  static func percentile(_ number: Int) -> String {
    let ending =
      switch (number % 10, number % 100) {
      case (_, 11...13): "th"
      case (1, _): "st"
      case (2, _): "nd"
      case (3, _): "rd"
      default: "th"
      }
    return "\(number)\(ending) percentile"
  }

  static func spokenKey(_ field: TrendsGrowthField, lines: Bool) -> String {
    let name = "\(source) for \(field.title.lowercased()) by age."
    return lines
      ? "\(name) Reference lines from bottom to top: 25th, 50th and 75th percentiles." : name
  }
}

/// A measurement in the list and its place in the WHO growth standards.
struct TrendsMeasurement: Equatable {
  let title: String
  var percentile: String?
}

extension TrendsText {
  /// About the longest line of the first two years.
  var widestMeasurement: TrendsMeasurement {
    TrendsMeasurement(
      title: growthUnits == .metric ? "Head size 44.4 cm" : "Weight 20 lb 14.4 oz",
      percentile: "42nd percentile")
  }

  struct TimeLabel: Equatable {
    let day: Int
    let text: String
  }

  func percentile(_ entry: UUID, _ field: TrendsGrowthField) -> String? {
    percentiles?.percentile(field, of: entry).map(PercentileText.percentile)
  }

  func hasPercentiles(_ entries: [TimelineEntry]) -> Bool {
    entries.contains { entry in
      TrendsGrowthField.allCases.contains { percentiles?.percentile($0, of: entry.id) != nil }
    }
  }

  func measurements(_ entry: TimelineEntry, spoken: Bool = false) -> [TrendsMeasurement] {
    guard case .growth(_, let measurement) = entry.shownValue else { return [] }
    return TrendsGrowthField.allCases.compactMap { field in
      let quantity: TrendsReading.Quantity? =
        switch field {
        case .weight: measurement.weight.map { .weight($0) }
        case .length: measurement.length.map { .length($0) }
        case .head: measurement.headCircumference.map { .length($0) }
        }
      return quantity.map {
        TrendsMeasurement(
          title: "\(field.title) \(self.reading($0, spoken: spoken))",
          percentile: percentile(entry.id, field))
      }
    }
  }

  func spokenMeasurements(_ entry: TimelineEntry) -> [String] {
    measurements(entry, spoken: true).map { line in
      [line.title, line.percentile].compactMap(\.self).joined(separator: ", ")
    }
  }

  /// The measured change per day. Rounded only here: whole grams or tenths of an ounce.
  func gain(_ gain: WeightGain, now: Date, spoken: Bool = false) -> String {
    let metric = growthUnits == .metric
    let size = Weight(value: abs(gain.gramsPerDay), unit: .grams)
    let amount =
      metric
      ? size.value(in: .grams).rounded() : (size.value(in: .pounds) * 160).rounded() / 10
    let number = amount.formatted(
      .number.precision(.fractionLength(0...(metric ? 0 : 1))).locale(locale))
    let loss = gain.gramsPerDay < 0
    let sign =
      amount == 0 ? "" : spoken ? (loss ? "Minus " : "Plus ") : (loss ? "\u{2212}" : "+")
    let name = metric ? "gram" : "ounce"
    let unit = spoken ? (amount == 1 ? name : "\(name)s") : (metric ? "g" : "oz")
    let day = dateStyle.month(spoken ? .wide : .abbreviated).day()
    let old = isYearBack(calendar.startOfDay(for: gain.since), now: now)
    return "\(sign)\(number) \(unit) a day since \(gain.since.formatted(old ? day.year() : day))"
  }

  // MARK: All time

  func allTime(_ period: TrendsPeriod, now: Date, spoken: Bool = false) -> String {
    guard period.days.count > 1 else { return "Today" }
    let start =
      spansYear(period, now: now)
      ? period.start.formatted(dateStyle.month(spoken ? .wide : .abbreviated).year())
      : period.start.formatted(dateStyle.month(spoken ? .wide : .abbreviated).day())
    return spoken ? "\(start) to Today" : "\(start) – Today"
  }

  private func spansYear(_ period: TrendsPeriod, now: Date) -> Bool {
    isYearBack(period.start, now: now)
  }

  private func isYearBack(_ start: Date, now: Date) -> Bool {
    calendar.date(byAdding: .year, value: 1, to: start).map { $0 <= now } ?? false
  }

  /// The start, then a few days, months or years as far as they fit `width`, then today. `labelWidth` is the
  /// room one of them takes.
  func timeLabels(_ period: TrendsPeriod, width: CGFloat, labelWidth: CGFloat) -> [TimeLabel] {
    let last = period.days.count - 1
    let today = TimeLabel(day: last, text: "Today")
    guard last > 0 else { return [today] }
    let short = last <= 45
    let year = spansYear(period, now: period.days[last])
    let first = TimeLabel(
      day: 0, text: year ? month(period.start) : shortDate(period.start))
    // The first and the last label end at the edges instead of being centered on their day.
    let room = labelWidth * 1.5 * CGFloat(last) / max(width, 1)
    guard room * 2 < CGFloat(last) || short else { return [first, today] }
    let between = period.days.indices.dropFirst().filter { index in
      short || calendar.component(.day, from: period.days[index]) == 1
    }
    let gap = labelWidth * (short ? 0.6 : 1) * CGFloat(last) / max(width, 1)
    for step in [1, 2, 3, 4, 6, 9, 12, 24, 60, 120] {
      let years = !short && step >= 12
      let named =
        years
        ? between.filter { calendar.component(.month, from: period.days[$0]) == 1 } : between
      let kept = named.enumerated().filter { ($0.offset + 1) % (years ? step / 12 : step) == 0 }
        .map(\.element)
      let distances = zip(kept, kept.dropFirst()).map { CGFloat($1 - $0) }
      guard kept.count <= 4, distances.allSatisfy({ $0 >= gap }) else { continue }
      let fitting = kept.filter {
        CGFloat($0) >= room && CGFloat(last - $0) >= room
      }
      let labels = fitting.map { index in
        let day = period.days[index]
        let number = calendar.component(.day, from: day)
        let text =
          years
          ? day.formatted(dateStyle.year())
          : !short ? month(day) : number == 1 ? shortDate(day) : "\(number)"
        return TimeLabel(day: index, text: text)
      }
      return [first] + labels + [today]
    }
    return [first, today]
  }

  private func month(_ date: Date) -> String { date.formatted(dateStyle.month(.abbreviated)) }

  func longDate(_ date: Date) -> String { date.formatted(dateStyle.month(.wide).day()) }
}
