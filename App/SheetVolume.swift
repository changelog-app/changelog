import Core
import Foundation

enum SheetVolume {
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

  static func step(for unit: VolumeUnit) -> Double { unit == .milliliters ? 10 : 0.5 }

  /// A number as far as it is typed: "3," counts as 3. Only the region's own decimal separator:
  /// "1.500" could mean two things.
  static func number(_ text: String, locale: Locale) -> Double? {
    let parts = text.components(separatedBy: locale.decimalSeparator ?? ".")
    guard parts.count <= 2,
      parts.allSatisfy({ $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) }),
      let value = try? Double(
        parts.last == "" ? parts[0] : text, format: .number.locale(locale), lenient: false),
      value.isFinite
    else { return nil }
    return value
  }

  /// "0", "0," or "," on the way to "0,5".
  static func startsNumber(_ text: String, locale: Locale) -> Bool {
    let separator = locale.decimalSeparator ?? "."
    return !text.isEmpty && (text == separator || number(text, locale: locale) == 0)
  }

  static func text(_ volume: Volume, in unit: VolumeUnit, locale: Locale) -> String {
    volume.value(in: unit).formatted(
      .number.locale(locale).grouping(.never).precision(.significantDigits(1...15)))
  }
}

/// An amount changed in whole steps from an entry, without the sheet.
struct AmountStep: Equatable {
  enum Limit: String {
    case minimum = "Minimum"
    case maximum = "Maximum"
  }

  static let pointsPerStep: CGFloat = 24
  /// Less than this reads as 0.
  private static let smallest = 0.01

  let volume: Volume
  var limit: Limit?

  static func count(for distance: CGFloat) -> Int { Int(distance / pointsPerStep) }

  /// No step keeps the original, value and unit. Above the sheet's maximum only a decrease is possible.
  static func from(_ original: Volume, in unit: VolumeUnit, steps: Int) -> Self {
    guard steps != 0 else { return Self(volume: original) }
    let start = original.value(in: unit)
    let step = SheetVolume.step(for: unit)
    let maximum = Double(SheetVolume.maximum(for: unit))
    let value: Double
    if steps > 0 {
      guard start < maximum else { return Self(volume: original, limit: .maximum) }
      value = min(maximum, start + Double(steps) * step)
    } else {
      let first = min(maximum, start - step)
      guard first >= smallest else { return Self(volume: original, limit: .minimum) }
      let more = min(Double(-steps - 1), ((first - smallest) / step).rounded(.down))
      value = first - more * step
    }
    // Repeated decimal steps leave binary dust, like 2.7 as 2.7000000000000002.
    let volume = Volume(value: (value * 1e9).rounded() / 1e9, unit: unit)
    return Self(volume: volume, limit: limit(of: volume))
  }

  static func limit(of volume: Volume) -> Limit? {
    if volume.value >= Double(SheetVolume.maximum(for: volume.unit)) { return .maximum }
    return volume.value - SheetVolume.step(for: volume.unit) < smallest ? .minimum : nil
  }

  static func number(_ value: Double, locale: Locale) -> String {
    value.formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(0...2)))
  }

  /// "+10 mL", "−0.5 fl oz".
  static func change(
    from original: Volume, to volume: Volume, in unit: VolumeUnit, locale: Locale
  ) -> String {
    let difference = volume.value(in: unit) - original.value(in: unit)
    return
      "\(difference < 0 ? "−" : "+")\(number(abs(difference), locale: locale)) \(unit.displayName)"
  }
}
