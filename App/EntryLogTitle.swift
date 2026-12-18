import Core
import Foundation

extension CareEvent {
  var savedTitle: String {
    switch kind {
    case .bottle: "Bottle saved on this iPhone"
    case .diaper(let kind): "\(kind.rawValue.capitalized) diaper saved on this iPhone"
    case .nursingStart, .nursingSwitch, .nursingStop: "Feed saved on this iPhone"
    case .growth: "Measurement saved on this iPhone"
    case .note: "Note saved on this iPhone"
    case .pumpStart, .pumpStop, .pump: "Pump saved on this iPhone"
    case .pumpAmount: "Pump amount saved on this iPhone"
    case .stopUndone: "Session resumed"
    case .correction(_, nil, _): "Entry removed from Timeline"
    case .correction: "Changes saved on this iPhone"
    }
  }
}

extension VolumeUnit {
  var displayName: String {
    switch self {
    case .milliliters: "mL"
    case .fluidOunces: "fl oz"
    }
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

  func text(
    _ weight: Weight, includeUnit: Bool = true, locale: Locale = .autoupdatingCurrent
  ) -> String {
    growthText(
      converted: (weight.value(in: weightUnit), weightUnit.symbol),
      recorded: (weight.value, weight.unit.symbol), includeUnit: includeUnit, locale: locale)
  }

  func text(
    _ length: Length, includeUnit: Bool = true, locale: Locale = .autoupdatingCurrent
  ) -> String {
    growthText(
      converted: (length.value(in: lengthUnit), lengthUnit.symbol),
      recorded: (length.value, length.unit.symbol), includeUnit: includeUnit, locale: locale)
  }
}

private func growthText(
  converted: (value: Double, symbol: String), recorded: (value: Double, symbol: String),
  includeUnit: Bool, locale: Locale
) -> String {
  let representable = converted.value > 0 && converted.value.isFinite
  let (value, symbol) = representable ? converted : recorded
  let style = FloatingPointFormatStyle<Double>.number.locale(locale)
    .grouping(.never).precision(.fractionLength(0...2))
  let text = value.formatted(style)
  // Keep tiny readings distinct from zero and extreme legacy readings legible.
  let scientific = value > 0 && (text == 0.0.formatted(style) || value >= 1e16)
  let number = scientific ? value.formatted(style.notation(.scientific)) : text
  return includeUnit || !representable ? "\(number) \(symbol)" : number
}

extension GrowthMeasurement {
  fileprivate func logTitle(in units: GrowthUnits) -> String {
    [
      weight.map { "Weight \(units.text($0))" },
      length.map { "Length \(units.text($0))" },
      headCircumference.map { "Head circumference \(units.text($0))" },
    ].compactMap { $0 }.joined(separator: ", ")
  }
}

extension Entry {
  func logTitle(
    in unit: VolumeUnit, growthUnits: GrowthUnits = .metric, spoken: Bool = false
  ) -> String {
    switch self {
    case .growth(_, let measurement): return measurement.logTitle(in: growthUnits)
    case .note(_, let text): return "Note: \(text)"
    case .bottle(_, let amount, let milk):
      let details = [amount?.description(in: unit, spoken: spoken), milk?.displayName.lowercased()]
        .compactMap { $0 }
        .joined(separator: spoken ? ", " : " ")
      return details.isEmpty ? "Bottle" : "Bottle, \(details)"
    case .pump(_, let amount, let duration):
      var parts = ["Pump"]
      if let amount { parts.append(amount.description(in: unit, spoken: spoken)) }
      if let duration {
        let minutes = (max(0, duration) / 60).rounded(.down)
        let unit = spoken ? (minutes == 1 ? "minute" : "minutes") : "min"
        parts.append("\(minutes.formatted()) \(unit)")
      }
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
        title += ", \(FeedText.pastDuration(seconds: end.timeIntervalSince(start)))"
      }
      return title
    }
  }
}

extension Volume {
  func value(in unit: VolumeUnit) -> Double {
    guard self.unit != unit else { return value }
    let millilitersPerUSFluidOunce = 29.5735295625
    return unit == .milliliters
      ? value * millilitersPerUSFluidOunce : value / millilitersPerUSFluidOunce
  }

  func formattedValue(in unit: VolumeUnit) -> String {
    guard self.unit != unit else { return value.formatted() }
    return value(in: unit).formatted(.number.precision(.significantDigits(1...3)))
  }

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
