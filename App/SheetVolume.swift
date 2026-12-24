import Core
import Foundation

enum SheetVolume {
  enum Kind { case bottle, pump }

  enum Validation: Equatable {
    case empty, invalid
    case valid(Volume)
    case tooLarge(Volume)

    var volume: Volume? {
      if case .valid(let volume) = self { return volume }
      return nil
    }

    var hint: String? {
      switch self {
      case .empty, .valid: nil
      case .invalid: "Enter an amount greater than zero, or leave it blank."
      case .tooLarge(let volume):
        "Enter up to \(maximum(for: volume.unit)) \(volume.unit.displayName), or leave it blank."
      }
    }
  }

  static func maximum(for unit: VolumeUnit) -> Int { unit == .milliliters ? 500 : 16 }

  static func presets(in unit: VolumeUnit, kind: Kind) -> [Int] {
    if unit == .milliliters { return kind == .bottle ? [60, 90, 120, 150] : [60, 90, 120] }
    return kind == .bottle ? [2, 3, 4, 5] : [2, 3, 4]
  }

  static func parse(_ text: String, unit: VolumeUnit, locale: Locale) -> Validation {
    guard !text.isEmpty else { return .empty }
    let parts = text.components(separatedBy: locale.decimalSeparator ?? ".")
    guard parts.count <= 2,
      parts.allSatisfy({ $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) }),
      let value = try? Double(text, format: .number.locale(locale), lenient: false),
      value.isFinite, value > 0
    else { return .invalid }
    let volume = Volume(value: value, unit: unit)
    return value <= Double(maximum(for: unit)) ? .valid(volume) : .tooLarge(volume)
  }

  static func suggested(_ volume: Volume?, in unit: VolumeUnit) -> Volume? {
    guard let volume, volume.value > 0, volume.value <= Double(maximum(for: volume.unit)),
      volume.value(in: unit) <= Double(maximum(for: unit))
    else { return nil }
    return volume
  }

  static func text(_ volume: Volume, in unit: VolumeUnit, locale: Locale) -> String {
    volume.value(in: unit).formatted(
      .number.locale(locale).grouping(.never).precision(.significantDigits(1...15)))
  }
}
