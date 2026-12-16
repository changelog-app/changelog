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

enum GrowthUnits: String {
  case metric, imperial

  var weightUnit: WeightUnit { self == .metric ? .kilograms : .pounds }
  var lengthUnit: LengthUnit { self == .metric ? .centimeters : .inches }
}

extension GrowthMeasurement {
  fileprivate func logTitle(in units: GrowthUnits) -> String {
    let weightUnit = units.weightUnit
    let lengthUnit = units.lengthUnit
    func quantity(_ raw: Double, _ unit: String, as value: Double, _ dest: String) -> String {
      if unit == dest || value == 0 {
        return "\(raw.formatted(.number.precision(.significantDigits(1...15)))) \(unit)"
      }
      return "\(value.formatted(.number.precision(.significantDigits(1...4)))) \(dest)"
    }
    return [
      weight.map {
        "Weight \(quantity($0.value, $0.unit.symbol, as: $0.value(in: weightUnit), weightUnit.symbol))"
      },
      length.map {
        "Length \(quantity($0.value, $0.unit.symbol, as: $0.value(in: lengthUnit), lengthUnit.symbol))"
      },
      headCircumference.map {
        "Head circumference \(quantity($0.value, $0.unit.symbol, as: $0.value(in: lengthUnit), lengthUnit.symbol))"
      },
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
        let minutes = max(0, Int(end.timeIntervalSince(start)) / 60)
        title += minutes >= 60 ? ", \(minutes / 60) h \(minutes % 60) min" : ", \(minutes) min"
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
