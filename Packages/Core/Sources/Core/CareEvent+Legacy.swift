import Foundation

private struct LegacyTag: CodingKey {
  let stringValue: String
  var intValue: Int? { nil }
  init(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { return nil }
}

private func legacyTag(_ decoder: Decoder) throws -> String {
  let keys = try decoder.container(keyedBy: LegacyTag.self).allKeys
  guard keys.count == 1, let tag = keys.first else {
    throw DecodingError.dataCorrupted(
      .init(codingPath: decoder.codingPath, debugDescription: "Expected exactly one v1 case"))
  }
  return tag.stringValue
}

extension KeyedDecodingContainer where Key == EventKey {
  func legacyKind() throws -> CareEvent.Kind {
    let decoder = try superDecoder(forKey: .kind)
    switch try legacyTag(decoder) {
    case "correction":
      let tag = try decoder.container(keyedBy: EventKey.self)
      let fields = try tag.nestedContainer(keyedBy: EventKey.self, forKey: .correction)
      let id = try fields.decode(UUID.self, forKey: .entryID)
      var replacement: Entry?
      if fields.contains(.replacement), try !fields.decodeNil(forKey: .replacement) {
        let entry = try fields.superDecoder(forKey: .replacement)
        switch try legacyTag(entry) {
        case "bottle", "diaper", "nursing", "growth", "note", "pumping", "pump":
          replacement = try Entry(from: entry)
        default: throw CareEvent.Unsupported()
        }
      }
      return .correction(entryID: id, replacement: replacement)
    case "bottle", "diaper", "growth", "note", "nursingStart", "nursingSwitch", "nursingStop",
      "pumpStart", "pumpStop", "pumpAmount", "pump", "stopUndone":
      return try CareEvent.Kind(from: decoder)
    default: throw CareEvent.Unsupported()
    }
  }
}

// A new string enum case is skippable; a number or an object in its place is corruption.
private func knownValue<T: RawRepresentable>(_ decoder: Decoder) throws -> T
where T.RawValue == String {
  let raw = try decoder.singleValueContainer().decode(String.self)
  guard let value = T(rawValue: raw) else { throw CareEvent.Unsupported() }
  return value
}

extension Side {
  public init(from decoder: Decoder) throws { self = try knownValue(decoder) }
}
extension DiaperKind {
  public init(from decoder: Decoder) throws { self = try knownValue(decoder) }
}
extension VolumeUnit {
  public init(from decoder: Decoder) throws { self = try knownValue(decoder) }
}
extension MilkType {
  public init(from decoder: Decoder) throws { self = try knownValue(decoder) }
}
extension WeightUnit {
  public init(from decoder: Decoder) throws { self = try knownValue(decoder) }
}
extension LengthUnit {
  public init(from decoder: Decoder) throws { self = try knownValue(decoder) }
}

extension GrowthMeasurement {
  private enum Field: String, CodingKey { case weight, length, headCircumference }

  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Field.self)
    var unknownUnit = false
    // Check every measurement's structure before skipping a future unit.
    func measurement<T: Decodable>(_ key: Field) throws -> T? {
      do {
        return try fields.decodeIfPresent(T.self, forKey: key)
      } catch is CareEvent.Unsupported {
        unknownUnit = true
        return nil
      }
    }
    try self.init(
      weight: measurement(.weight), length: measurement(.length),
      headCircumference: measurement(.headCircumference))
    if unknownUnit { throw CareEvent.Unsupported() }
  }
}
