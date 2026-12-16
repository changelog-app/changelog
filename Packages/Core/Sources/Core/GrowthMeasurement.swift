public enum WeightUnit: String, Codable, CaseIterable, Sendable {
  case kilograms, pounds

  public var symbol: String { self == .kilograms ? "kg" : "lb" }
}

public struct Weight: Codable, Equatable, Sendable {
  public let value: Double
  public let unit: WeightUnit

  public init(value: Double, unit: WeightUnit) {
    self.value = value
    self.unit = unit
  }

  public func value(in target: WeightUnit) -> Double {
    guard target != unit else { return value }
    return target == .kilograms ? value * 0.45359237 : value / 0.45359237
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
    self.value = value
    self.unit = unit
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
    let values = [weight?.value, length?.value, headCircumference?.value].compactMap { $0 }
    guard !values.isEmpty, values.allSatisfy({ $0.isFinite && $0 > 0 }) else { return false }
    if let weight, !weight.value(in: .pounds).isFinite { return false }
    return [length, headCircumference].compactMap { $0 }.allSatisfy {
      $0.value(in: .centimeters).isFinite
    }
  }
}
