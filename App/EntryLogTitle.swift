import Core
import Foundation

extension CareEvent {
  var savedTitle: String {
    switch kind {
    case .bottle: "Bottle saved"
    case .diaper(let kind): "\(kind.rawValue.capitalized) diaper saved"
    case .nursingStart, .nursingSwitch, .nursingStop: "Feed saved"
    case .growth: "Measurement saved"
    case .note: "Note saved"
    case .pumpStart, .pumpStop, .pump: "Pump saved"
    case .pumpAmount: "Pump amount saved"
    case .stopUndone: "Session resumed"
    case .correction(_, nil, _): "Entry removed from Timeline"
    case .correction: "Changes saved"
    }
  }

  /// The time people see: a pump's event holds its end, they see its start.
  var shownDate: Date {
    guard case .pump(let amount, let duration) = kind else { return date }
    return Entry.pump(end: date, amount: amount, duration: duration).date
  }

  func saveAnnouncement(
    endedAt: Date? = nil, now: Date = Date()
  ) -> String {
    switch kind {
    case .stopUndone: return "Nursing resumed"
    case .bottle, .diaper, .nursingStart, .pump:
      let minutes = (now.timeIntervalSince(endedAt ?? shownDate) / 60).rounded()
      guard (1...Double(LogTimeOffset.maximumMinutes)).contains(minutes) else { return savedTitle }
      let started = if case .pump = kind { "started " } else { "" }
      return "\(savedTitle), \(started)\(LogTimeOffset(minutes: Int(minutes)).spokenLabel)"
    default: return savedTitle
    }
  }

  /// "Changes saved. Bottle, 130 milliliters."
  var amountAnnouncement: String {
    guard case .correction(_, let entry?, _) = kind, let amount = entry.recordedAmount else {
      return savedTitle
    }
    let spoken = amount.description(in: amount.unit, spoken: true)
    let limit = AmountStep.limit(of: amount).map { " \($0.rawValue)." } ?? ""
    return "\(savedTitle). \(entry.amountKind), \(spoken).\(limit)"
  }
}

extension MilkType {
  var displayName: String {
    switch self {
    case .breastMilk: "Breast milk"
    case .formula: "Formula"
    }
  }
}

extension GrowthUnits {
  var weightUnit: WeightUnit { self == .metric ? .kilograms : .pounds }
  var lengthUnit: LengthUnit { self == .metric ? .centimeters : .inches }

  /// The Growth drawer enters grams. Summaries stay in kilograms.
  var entryWeightUnit: WeightUnit { self == .metric ? .grams : .pounds }

  func text(
    _ weight: Weight, spoken: Bool = false, locale: Locale = .autoupdatingCurrent
  ) -> String {
    if self == .imperial, let split = PoundsAndOunces(weight) {
      return split.text(spoken: spoken, locale: locale)
    }
    return text(weight, in: weightUnit, spoken: spoken, locale: locale)
  }

  func entryText(
    _ weight: Weight, includeUnit: Bool = true, spoken: Bool = false, locale: Locale
  ) -> String {
    if includeUnit, self == .imperial { return text(weight, spoken: spoken, locale: locale) }
    return text(
      weight, in: entryWeightUnit, includeUnit: includeUnit, spoken: spoken, locale: locale)
  }

  private func text(
    _ weight: Weight, in unit: WeightUnit, includeUnit: Bool = true, spoken: Bool, locale: Locale
  ) -> String {
    growthText(
      converted: (weight.value(in: unit), unit.names(spoken: spoken)),
      recorded: (weight.value, weight.unit.names(spoken: spoken)),
      includeUnit: includeUnit, locale: locale)
  }

  func text(
    _ length: Length, includeUnit: Bool = true, spoken: Bool = false,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    growthText(
      converted: (length.value(in: lengthUnit), lengthUnit.names(spoken: spoken)),
      recorded: (length.value, length.unit.names(spoken: spoken)),
      includeUnit: includeUnit, locale: locale)
  }
}

private struct UnitNames {
  let one: String
  let many: String
}

extension WeightUnit {
  fileprivate func names(spoken: Bool) -> UnitNames {
    guard spoken else { return UnitNames(one: symbol, many: symbol) }
    return switch self {
    case .grams: UnitNames(one: "gram", many: "grams")
    case .kilograms: UnitNames(one: "kilogram", many: "kilograms")
    case .pounds: UnitNames(one: "pound", many: "pounds")
    }
  }
}

extension LengthUnit {
  fileprivate func names(spoken: Bool) -> UnitNames {
    guard spoken else { return UnitNames(one: symbol, many: symbol) }
    return switch self {
    case .centimeters: UnitNames(one: "centimeter", many: "centimeters")
    case .inches: UnitNames(one: "inch", many: "inches")
    }
  }
}

/// A weight rounded once, to tenths of an ounce, then split: 15.96 oz becomes the next pound.
struct PoundsAndOunces {
  private let pounds: Int
  private let tenths: Int

  /// Nil for a weight that would read as zero or has too many digits to split.
  init?(_ weight: Weight) {
    let total = (weight.value(in: .pounds) * 160).rounded()
    guard total >= 1, total < 1e15 else { return nil }
    pounds = Int(total) / 160
    tenths = Int(total) % 160
  }

  func poundText(locale: Locale) -> String {
    pounds.formatted(.number.locale(locale).grouping(.never))
  }

  func ounceText(locale: Locale) -> String { ounces(1...1, locale) }

  func text(spoken: Bool, locale: Locale) -> String {
    let whole = poundText(locale: locale)
    guard spoken else { return "\(whole) lb \(ounceText(locale: locale)) oz" }
    return "\(whole) \(pounds == 1 ? "pound" : "pounds") "
      + "\(ounces(0...1, locale)) \(tenths == 10 ? "ounce" : "ounces")"
  }

  private func ounces(_ decimals: ClosedRange<Int>, _ locale: Locale) -> String {
    (Double(tenths) / 10).formatted(.number.locale(locale).precision(.fractionLength(decimals)))
  }
}

private func growthText(
  converted: (value: Double, unit: UnitNames), recorded: (value: Double, unit: UnitNames),
  includeUnit: Bool, locale: Locale
) -> String {
  let representable = converted.value > 0 && converted.value.isFinite
  let (value, unit) = representable ? converted : recorded
  let style = FloatingPointFormatStyle<Double>.number.locale(locale)
    .grouping(.never).precision(.fractionLength(0...2))
  let text = value.formatted(style)
  // Keep tiny readings distinct from zero and extreme legacy readings legible.
  let scientific = value > 0 && (text == 0.0.formatted(style) || value >= 1e16)
  let number = scientific ? value.formatted(style.notation(.scientific)) : text
  let name = text == 1.0.formatted(style) ? unit.one : unit.many
  return includeUnit || !representable ? "\(number) \(name)" : number
}

extension GrowthMeasurement {
  fileprivate func logTitle(in units: GrowthUnits, spoken: Bool) -> String {
    [
      weight.map { "Weight \(units.text($0, spoken: spoken))" },
      length.map { "Length \(units.text($0, spoken: spoken))" },
      headCircumference.map { "Head circumference \(units.text($0, spoken: spoken))" },
    ].compactMap { $0 }.joined(separator: ", ")
  }
}

extension Entry {
  func logTitle(
    in unit: VolumeUnit, growthUnits: GrowthUnits = .metric, spoken: Bool = false
  ) -> String {
    switch self {
    case .growth(_, let measurement):
      return measurement.logTitle(in: growthUnits, spoken: spoken)
    case .note(_, let text): return "Note: \(text)"
    case .bottle(_, let amount, let milk):
      let details = [amount?.description(in: unit, spoken: spoken), milk?.displayName.lowercased()]
        .compactMap { $0 }
        .joined(separator: spoken ? ", " : " ")
      return details.isEmpty ? "Bottle" : "Bottle, \(details)"
    case .pump(_, let amount, let duration):
      var parts = ["Pump"]
      if let amount { parts.append(amount.description(in: unit, spoken: spoken)) }
      if let duration { parts.append(FeedText.pastDuration(seconds: duration, spoken: spoken)) }
      return parts.joined(separator: ", ")
    case .pumping: return "Pumping"
    case .diaper(_, let kind): return "Diaper, \(kind.rawValue)"
    case .nursing(let start, let end, let side):
      var title = "Nursing"
      if let side {
        title += ", \(side.rawValue)"
        if end == nil { title += side == .both ? " sides" : " side" }
      }
      if let end {
        let duration = FeedText.pastDuration(seconds: end.timeIntervalSince(start), spoken: spoken)
        title += ", \(duration)"
      }
      return title
    }
  }
}

extension Entry {
  var amountKind: String { if case .pump = self { "Pump" } else { "Bottle" } }
}

extension TimelineEntry {
  var shownValue: Entry {
    guard case .nursing(let start, let end, _) = value else { return value }
    return .nursing(start: start, end: end, side: shownNursingSide)
  }

  func shownLogTitle(
    in unit: VolumeUnit, growthUnits: GrowthUnits = .metric, spoken: Bool = false
  ) -> String {
    if let nursingSplit {
      let lines = FeedText.nursingSplitLines(nursingSplit)
      return spoken ? lines.spoken : lines.title
    }
    return shownValue.logTitle(in: unit, growthUnits: growthUnits, spoken: spoken)
  }
}

extension CareEvent {
  func failedCorrectionTitle(
    in unit: VolumeUnit, growthUnits: GrowthUnits, projected: TimelineEntry?
  ) -> String? {
    guard case .correction(_, let replacement, _) = kind else { return nil }
    if case .note = replacement { return "Edit note" }
    let title =
      projected?.shownLogTitle(in: unit, growthUnits: growthUnits, spoken: true)
      ?? replacement?.logTitle(in: unit, growthUnits: growthUnits, spoken: true)
    return title.map { "Edit: \($0)" } ?? "Remove entry"
  }
}

extension Volume {
  fileprivate func description(in unit: VolumeUnit, spoken: Bool) -> String {
    let number = formattedValue(in: unit)
    let singular = number == 1.formatted()
    let label =
      switch unit {
      case .milliliters: singular ? "milliliter" : "milliliters"
      case .fluidOunces: singular ? "fluid ounce" : "fluid ounces"
      }
    return "\(number) \(spoken ? label : unit.displayName)"
  }
}
