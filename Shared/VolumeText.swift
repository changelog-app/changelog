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

extension Volume {
  func formattedValue(in unit: VolumeUnit) -> String {
    guard self.unit != unit else { return value.formatted() }
    return value(in: unit).formatted(.number.precision(.significantDigits(1...3)))
  }
}
