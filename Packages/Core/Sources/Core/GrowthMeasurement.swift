public enum WeightUnit: String, Codable, CaseIterable, Sendable {
  case grams, kilograms, pounds

  public var symbol: String {
    switch self {
    case .grams: "g"
    case .kilograms: "kg"
    case .pounds: "lb"
    }
  }

  fileprivate var gramsPerUnit: Double {
    switch self {
    case .grams: 1
    case .kilograms: 1000
    case .pounds: 453.59237
    }
  }
}

public struct Weight: Codable, Equatable, Sendable {
  public let value: Double
  public let unit: WeightUnit

  public init(value: Double, unit: WeightUnit) {
    let grams = value * unit.gramsPerUnit
    let representable = grams > 0 && grams.isFinite
    self.value = representable ? grams : value
    self.unit = representable ? .grams : unit
  }

  public func value(in target: WeightUnit) -> Double {
    guard target != unit else { return value }
    if unit == .grams { return value / target.gramsPerUnit }
    return value * (unit.gramsPerUnit / target.gramsPerUnit)
  }
}

public enum LengthUnit: String, Codable, CaseIterable, Sendable {
  case centimeters, inches

  public var symbol: String { self == .centimeters ? "cm" : "in" }
}

public struct Length: Codable, Equatable, Sendable {
  public let value: Double
  public let unit: LengthUnit

  public init(value: Double, unit: LengthUnit) {
    let centimeters = unit == .centimeters ? value : value * 2.54
    let representable = centimeters > 0 && centimeters.isFinite
    self.value = representable ? centimeters : value
    self.unit = representable ? .centimeters : unit
  }

  public func value(in target: LengthUnit) -> Double {
    guard target != unit else { return value }
    return target == .centimeters ? value * 2.54 : value / 2.54
  }
}

public struct GrowthMeasurement: Codable, Equatable, Sendable {
  public let weight: Weight?
  public let length: Length?
  public let headCircumference: Length?

  public init(weight: Weight? = nil, length: Length? = nil, headCircumference: Length? = nil) {
    self.weight = weight
    self.length = length
    self.headCircumference = headCircumference
  }

  public var isValid: Bool {
    isValid(preserving: nil)
  }

  /// An edit can keep an untouched legacy value in its stored unit.
  public func isValid(preserving original: GrowthMeasurement?) -> Bool {
    let values = [weight?.value, length?.value, headCircumference?.value].compactMap { $0 }
    guard !values.isEmpty, values.allSatisfy({ $0.isFinite && $0 > 0 }) else { return false }
    if let weight, weight.unit != .grams && weight != original?.weight { return false }
    if let length, length.unit != .centimeters && length != original?.length { return false }
    guard let head = headCircumference else { return true }
    return head.unit == .centimeters || head == original?.headCircumference
  }

  var canonicalized: Self {
    Self(
      weight: weight.map { Weight(value: $0.value, unit: $0.unit) },
      length: length.map { Length(value: $0.value, unit: $0.unit) },
      headCircumference: headCircumference.map { Length(value: $0.value, unit: $0.unit) })
  }
}

extension Entry {
  /// A correction can't store pounds or inches: the same measurement in grams and centimeters.
  public var canonicalizingGrowth: Self {
    guard case .growth(let date, let measurement) = self else { return self }
    return .growth(date: date, measurement: measurement.canonicalized)
  }
}

extension CareEvent {
  var canonicalizingGrowth: Self {
    let updated: Kind
    switch kind {
    case .growth(let measurement):
      updated = .growth(measurement.canonicalized)
    case .correction(let id, let replacement?, let observed):
      updated = .correction(
        entryID: id, replacement: replacement.canonicalizingGrowth, observed: observed)
    default: return self
    }
    return Self(storedID: id, date: date, kind: updated, by: by, hlc: hlc)
  }
}
