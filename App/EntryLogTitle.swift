import Core
import Foundation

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

extension Entry {
  func logTitle(in unit: VolumeUnit, spoken: Bool = false) -> String {
    switch self {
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
