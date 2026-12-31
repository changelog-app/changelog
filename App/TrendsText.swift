import Core
import Foundation

extension TrendsCategory {
  var title: String {
    switch self {
    case .feeding: "Feeding"
    case .diapers: "Diapers"
    case .pumping: "Pumping"
    case .growth: "Growth"
    }
  }

  fileprivate var nothing: String {
    switch self {
    case .feeding: "No feeds"
    case .diapers: "No diapers"
    case .pumping: "No pumping sessions"
    case .growth: "No measurements"
    }
  }
}

extension TrendsGrowthField {
  var title: String {
    switch self {
    case .weight: "Weight"
    case .length: "Length"
    case .head: "Head size"
    }
  }
}

/// Words and numbers of the Trends tab.
struct TrendsText {
  struct Row: Equatable {
    let title: String
    var detail: String?
    /// Growth only: one line each.
    var measurements: [TrendsMeasurement] = []
    let spoken: String
  }

  let calendar: Calendar
  var locale = Locale.autoupdatingCurrent
  let volumeUnit: VolumeUnit
  let growthUnits: GrowthUnits
  /// Nil without a birth date or a sex.
  var percentiles: GrowthPercentiles?

  // MARK: Dates

  var dateStyle: Date.FormatStyle {
    Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
  }

  /// `narrow` shortens the month of another year.
  func range(_ period: TrendsPeriod, now: Date, narrow: Bool = false) -> String {
    guard period.span != .allTime else { return allTime(period, now: now) }
    let sameYear = calendar.isDate(period.start, equalTo: now, toGranularity: .year)
    guard period.span == .week else {
      let month = dateStyle.month(narrow && !sameYear ? .abbreviated : .wide)
      return period.start.formatted(sameYear ? month : month.year())
    }
    let last = period.days[period.days.count - 1]
    var style = Date.IntervalFormatStyle(
      locale: locale, calendar: calendar, timeZone: calendar.timeZone
    ).month(.abbreviated).day()
    if !sameYear { style = style.year() }
    return style.format(period.start..<last)
  }

  func day(_ day: Date) -> String {
    day.formatted(dateStyle.weekday(.abbreviated).month(.abbreviated).day())
  }

  private func fullDay(_ day: Date) -> String {
    day.formatted(dateStyle.weekday(.wide).month(.wide).day())
  }

  func weekdayName(_ day: Date) -> String { day.formatted(dateStyle.weekday(.wide)) }

  func shortDate(_ date: Date) -> String {
    date.formatted(dateStyle.month(.abbreviated).day())
  }

  func time(_ date: Date) -> String {
    date.formatted(
      Date.FormatStyle(
        time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
  }

  /// Two letters where one would name two days.
  func weekday(_ day: Date) -> String {
    ["Su", "M", "T", "W", "Th", "F", "Sa"][calendar.component(.weekday, from: day) - 1]
  }

  // MARK: Values

  func volume(_ milliliters: Double, spoken: Bool = false) -> String {
    let value = displayed(milliliters)
    let number: FloatingPointFormatStyle<Double> =
      value < 1000
      ? .number.precision(.significantDigits(1...3)) : .number.precision(.fractionLength(0))
    let text = value.formatted(number.locale(locale))
    guard spoken else { return "\(text) \(volumeUnit.displayName)" }
    let one = text == 1.formatted(.number.locale(locale))
    switch volumeUnit {
    case .milliliters: return "\(text) \(one ? "milliliter" : "milliliters")"
    case .fluidOunces: return "\(text) \(one ? "fluid ounce" : "fluid ounces")"
    }
  }

  func displayed(_ milliliters: Double) -> Double {
    Volume(value: milliliters, unit: .milliliters).value(in: volumeUnit)
  }

  func value(_ quantity: TrendsReading.Quantity) -> Double {
    switch quantity {
    case .weight(let weight): weight.value(in: growthUnits.weightUnit)
    case .length(let length): length.value(in: growthUnits.lengthUnit)
    }
  }

  /// A scale line in pounds. Empty parts are left out.
  func tick(_ pounds: Double) -> String {
    let ounces = Int((pounds * 16).rounded())
    let parts = [(ounces / 16, "lb"), (ounces % 16, "oz")].filter { $0.0 > 0 }
      .map { "\($0.0.formatted(.number.locale(locale).grouping(.never))) \($0.1)" }
    return parts.isEmpty ? "0 lb" : parts.joined(separator: " ")
  }

  func reading(_ quantity: TrendsReading.Quantity, spoken: Bool = false) -> String {
    switch quantity {
    case .weight(let weight): growthUnits.text(weight, spoken: spoken, locale: locale)
    case .length(let length): growthUnits.text(length, spoken: spoken, locale: locale)
    }
  }

  private func count(_ number: Int, _ one: String, _ many: String? = nil) -> String {
    "\(number.formatted(.number.locale(locale))) \(number == 1 ? one : many ?? one + "s")"
  }

  private func nursing(_ values: TrendsValues) -> String? {
    values.nursingSessions == 0 ? nil : count(values.nursingSessions, "nursing session")
  }

  private func joined(_ parts: [String?]) -> String {
    parts.compactMap { $0 }.joined(separator: " · ")
  }

  // MARK: Period

  func headline(
    _ category: TrendsCategory, values: TrendsValues, range: String
  ) -> (value: String, detail: String) {
    guard values.entryCount(category) > 0 else { return (category.nothing, range) }
    switch category {
    case .feeding where values.bottles == 0:
      return (nursing(values) ?? category.nothing, "No bottles")
    case .feeding where values.bottles == values.bottlesWithoutAmount:
      return ("No amounts recorded", joined([count(values.bottles, "bottle"), nursing(values)]))
    case .feeding:
      return (volume(values.bottleVolume), joined(["Bottle", nursing(values)]))
    case .diapers:
      return (
        count(values.diapers, "diaper"),
        joined(["\(values.wet) wet", "\(values.dirty) dirty", "\(values.mixed) mixed"])
      )
    case .pumping, .growth:
      let sessions = count(values.pumpSessions, "pumping session")
      return values.pumpSessions == values.pumpsWithoutAmount
        ? ("No amounts recorded", sessions) : (volume(values.pumped), sessions)
    }
  }

  /// The value of one day, or of the whole period above its list.
  func summary(
    _ category: TrendsCategory, values: TrendsValues, beforeFirstEntry: Bool = false
  ) -> String {
    guard !beforeFirstEntry else { return "Before first entry" }
    guard values.entryCount(category) > 0 else { return category.nothing }
    switch category {
    case .feeding:
      let known = values.bottles > values.bottlesWithoutAmount
      let bottles =
        known ? volume(values.bottleVolume) : values.bottles > 0 ? "No amounts recorded" : nil
      return joined([bottles, nursing(values)])
    case .diapers: return count(values.diapers, "diaper")
    case .pumping:
      let known = values.pumpSessions > values.pumpsWithoutAmount
      return joined([
        known ? volume(values.pumped) : "No amounts recorded",
        count(values.pumpSessions, "session"),
      ])
    case .growth: return count(values.measurements, "measurement")
    }
  }

  func missing(_ category: TrendsCategory, values: TrendsValues) -> String? {
    let (number, noun) =
      switch category {
      case .feeding: (values.bottlesWithoutAmount, "bottle")
      case .pumping: (values.pumpsWithoutAmount, "session")
      case .diapers, .growth: (0, "")
      }
    return number == 0 ? nil : "\(count(number, noun)) without an amount"
  }

  func logStart(_ start: Date) -> String {
    "Log starts \(start.formatted(dateStyle.weekday(.wide).month(.abbreviated).day()))"
  }

  /// The line under the chart. A log that starts with the period leaves no blank days to explain.
  func footnote(
    _ category: TrendsCategory, values: TrendsValues, logStart start: Date?, period: TrendsPeriod
  ) -> String? {
    let missing = missing(category, values: values)
    guard let start, period.span != .allTime, start > period.start, period.contains(start)
    else { return missing }
    guard let missing else { return logStart(start) }
    return joined(["Log starts \(shortDate(start))", missing])
  }

  // MARK: Spoken

  func spokenDay(
    _ day: Date, category: TrendsCategory, values: TrendsValues,
    growth: (field: TrendsGrowthField, entries: [TimelineEntry]) = (.weight, []),
    gain: String? = nil, beforeFirstEntry: Bool
  ) -> String {
    var parts = [fullDay(day), "Selected"]
    if beforeFirstEntry {
      parts.append("Before first entry")
    } else if values.entryCount(category) == 0 {
      parts.append("No entries")
    } else {
      parts += spokenValues(category, values: values)
      if category == .growth {
        var lines = growth.entries.reversed().flatMap(spokenMeasurements)
        if let last = lines.lastIndex(where: { $0.hasPrefix(growth.field.title) }) {
          if let gain { lines.insert(gain, at: last + 1) }
        } else {
          parts.append("No \(growth.field.title.lowercased()) reading")
        }
        parts += lines
      }
      if let missing = missing(category, values: values) { parts.append(missing) }
    }
    return parts.joined(separator: ". ") + "."
  }

  private func spokenValues(_ category: TrendsCategory, values: TrendsValues) -> [String] {
    func part(_ name: String, _ milliliters: Double) -> String? {
      milliliters > 0 ? "\(name) \(volume(milliliters, spoken: true))" : nil
    }
    switch category {
    case .feeding:
      let known = values.bottles > values.bottlesWithoutAmount
      return [
        known ? "Bottle \(volume(values.bottleVolume, spoken: true))" : nil,
        part("Breast milk", values.breastMilk), part("Formula", values.formula),
        part("Unknown milk type", values.unknownMilk), nursing(values),
      ].compactMap { $0 }
    case .diapers:
      return [
        count(values.diapers, "diaper"), "\(values.wet) wet", "\(values.dirty) dirty",
        "\(values.mixed) mixed",
      ]
    case .pumping:
      let known = values.pumpSessions > values.pumpsWithoutAmount
      return [
        known ? volume(values.pumped, spoken: true) : nil,
        count(values.pumpSessions, "pumping session"),
      ].compactMap { $0 }
    case .growth: return []
    }
  }

  // MARK: Rows

  /// `showsTime`: a measurement on a day with several. Others always have their time.
  func row(_ entry: TimelineEntry, showsTime: Bool = false) -> Row {
    let spoken = entry.shownLogTitle(in: volumeUnit, growthUnits: growthUnits, spoken: true)
    switch entry.shownValue {
    case .bottle(_, let amount, let milk):
      let detail = milk == nil ? "Milk type not recorded" : nil
      return Row(
        title: "\(milk?.displayName ?? "Bottle") · \(recorded(amount))", detail: detail,
        spoken: joined([spoken, amount == nil ? "No amount" : nil, detail], by: ". "))
    case .pump(_, let amount, let duration):
      let length = duration.map { FeedText.pastDuration(seconds: $0) }
      return Row(
        title: joined(["Pump", recorded(amount), length]),
        spoken: joined([spoken, amount == nil ? "No amount" : nil], by: ". "))
    case .nursing(let start, let end, let side):
      let split = entry.nursingSplit.map { FeedText.nursingSplitLines($0) }
      let name = side.map { $0 == .both ? "Nursing, both sides" : "Nursing, \($0.rawValue)" }
      let length = end.map { FeedText.pastDuration(seconds: $0.timeIntervalSince(start)) }
      let detail = split?.inline ?? (side == nil ? "Side not recorded" : nil)
      return Row(
        title: joined([name ?? "Nursing", split?.duration ?? length]), detail: detail,
        spoken: joined([spoken, side == nil ? detail : nil], by: ". "))
    case .diaper(_, let kind): return Row(title: kind.rawValue.capitalized, spoken: spoken)
    case .growth(let date, _):
      let lines = measurements(entry)
      let clock = showsTime ? time(date) : nil
      let stamp = [longDate(date), clock].compactMap(\.self).joined(separator: ", ")
      return Row(
        title: lines.map(\.title).joined(separator: ", "), measurements: lines,
        spoken: ([stamp] + spokenMeasurements(entry)).joined(separator: ". ") + ".")
    case .note, .pumping: return Row(title: spoken, spoken: spoken)
    }
  }

  private func recorded(_ amount: Volume?) -> String {
    amount.map { "\($0.formattedValue(in: volumeUnit)) \(volumeUnit.displayName)" } ?? "No amount"
  }

  private func joined(_ parts: [String?], by separator: String) -> String {
    parts.compactMap { $0 }.joined(separator: separator)
  }
}
