import Foundation

enum EventKey: String, CodingKey {
  case version = "v"
  case timestamp = "at"
  case caregiver = "by"
  case id, type, hlc
  case amountValue, amountUnit, milk, side, start, end, stop, durationSec, diaper, measurement, text
  case entry, replacement, observed, kind
  case date, correction, entryID  // v1
}

extension CareEvent {
  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: EventKey.self)
    let id = try fields.decode(UUID.self, forKey: .id)
    guard fields.contains(.version) else {
      try self.init(
        legacyID: id, date: fields.decode(Date.self, forKey: .date), kind: fields.legacyKind())
      return
    }

    let version = try fields.decode(Int.self, forKey: .version)
    if version > 2 { throw Unsupported() }
    guard version == 2 else { throw fields.invalid(.version, "Invalid version") }
    let date = try fields.date(.timestamp)
    let caregiver = try fields.decode(UUID?.self, forKey: .caregiver)
    var clock = try fields.nestedUnkeyedContainer(forKey: .hlc)
    let hlc = try HLC(wall: clock.decode(Int64.self), counter: clock.decode(Int64.self))
    guard clock.isAtEnd, hlc.counter >= 0 else { throw fields.invalid(.hlc, "Invalid clock") }
    try self.init(storedID: id, date: date, kind: fields.kind(), by: caregiver, hlc: hlc)
  }

  public func encode(to encoder: Encoder) throws {
    var fields = encoder.container(keyedBy: EventKey.self)
    try fields.encode(2, forKey: .version)
    try fields.encode(id.uuidString.lowercased(), forKey: .id)
    try fields.encodeDate(date, forKey: .timestamp)
    try fields.encode(by?.uuidString.lowercased(), forKey: .caregiver)
    guard hlc.counter >= 0 else {
      throw EncodingError.invalidValue(
        hlc, .init(codingPath: fields.codingPath, debugDescription: "Invalid clock"))
    }
    try fields.encode([hlc.wall, hlc.counter], forKey: .hlc)
    try fields.encodeKind(kind)
  }
}

extension KeyedEncodingContainer where Key == EventKey {
  fileprivate mutating func encodeKind(_ kind: CareEvent.Kind) throws {
    let type: String
    switch kind {
    case .bottle(let amount, let milk):
      type = "bottle"
      try encodeVolume(amount)
      try encodeMilk(milk)
    case .nursingStart(let side):
      type = "nursingStart"
      try encodeIfPresent(side, forKey: .side)
    case .nursingSwitch(let start, let side):
      type = "nursingSwitch"
      try encode(start.uuidString.lowercased(), forKey: .start)
      try encode(side, forKey: .side)
    case .nursingStop(let start):
      type = "nursingStop"
      try encode(start.uuidString.lowercased(), forKey: .start)
    case .pumpStart: type = "pumpStart"
    case .pumpStop(let start):
      type = "pumpStop"
      try encode(start.uuidString.lowercased(), forKey: .start)
    case .pumpAmount(let stop, let amount):
      type = "pumpAmount"
      try encode(stop.uuidString.lowercased(), forKey: .stop)
      try encodeVolume(amount)
    case .pump(let amount, let duration):
      type = "pump"
      try encodeVolume(amount)
      try encodeIfPresent(duration, forKey: .durationSec)
    case .stopUndone(let stop):
      type = "stopUndone"
      try encode(stop.uuidString.lowercased(), forKey: .stop)
    case .diaper(let diaper):
      type = "diaper"
      try encode(diaper, forKey: .diaper)
    case .growth(let measurement):
      type = "growth"
      try encode(measurement, forKey: .measurement)
    case .note(let text):
      type = "note"
      try encode(text, forKey: .text)
    case .correction(let entry, let replacement, let observed):
      type = "correction"
      try encode(entry.uuidString.lowercased(), forKey: .entry)
      try encode(replacement.map(WireEntry.init), forKey: .replacement)
      try encode(observed.map { $0.uuidString.lowercased() }, forKey: .observed)
    }
    try encode(type, forKey: .type)
  }
}

extension KeyedDecodingContainer where Key == EventKey {
  fileprivate func kind() throws -> CareEvent.Kind {
    switch try decode(String.self, forKey: .type) {
    case "bottle":
      let bottle = try bottleFields()
      return .bottle(amount: bottle.amount, milk: bottle.milk)
    case "nursingStart": return try .nursingStart(side: decodeIfPresent(Side.self, forKey: .side))
    case "nursingSwitch":
      return try .nursingSwitch(
        startID: decode(UUID.self, forKey: .start), side: decode(Side.self, forKey: .side))
    case "nursingStop": return try .nursingStop(startID: decode(UUID.self, forKey: .start))
    case "pumpStart": return .pumpStart
    case "pumpStop": return try .pumpStop(startID: decode(UUID.self, forKey: .start))
    case "pumpAmount":
      let stop = try decode(UUID.self, forKey: .stop)
      guard let amount = try volume() else { throw invalid(.amountValue, "Expected volume") }
      return .pumpAmount(stopID: stop, amount: amount)
    case "pump":
      let duration = try decodeIfPresent(Double.self, forKey: .durationSec)
      return try .pump(amount: volume(), duration: duration)
    case "stopUndone": return try .stopUndone(stopID: decode(UUID.self, forKey: .stop))
    case "diaper": return try .diaper(decode(DiaperKind.self, forKey: .diaper))
    case "growth": return try .growth(decode(GrowthMeasurement.self, forKey: .measurement))
    case "note": return try .note(decode(String.self, forKey: .text))
    case "correction":
      let entry = try decode(UUID.self, forKey: .entry)
      let observed = try decode([UUID].self, forKey: .observed)
      return try .correction(
        entryID: entry, replacement: decode(WireEntry?.self, forKey: .replacement)?.value,
        observed: observed)
    default: throw CareEvent.Unsupported()
    }
  }

  func invalid(_ key: Key, _ reason: String) -> DecodingError {
    .dataCorruptedError(forKey: key, in: self, debugDescription: reason)
  }

  func date(_ key: Key) throws -> Date {
    let millis = try decode(Int64.self, forKey: key)
    let date = Date(timeIntervalSince1970: Double(millis) / 1000)
    guard CareEvent.milliseconds(date) == millis else { throw invalid(key, "Unrepresentable date") }
    return date
  }

  func volume() throws -> Volume? {
    let value = try decodeIfPresent(Double.self, forKey: .amountValue)
    let unit = try decodeIfPresent(String.self, forKey: .amountUnit)
    switch (value, unit) {
    case (nil, nil): return nil
    case (nil, _), (_, nil): throw invalid(.amountUnit, "Expected volume value and unit together")
    case (let amount?, "ml"): return Volume(value: amount, unit: .milliliters)
    case (let amount?, "floz"): return Volume(value: amount, unit: .fluidOunces)
    default: throw CareEvent.Unsupported()
    }
  }

  func bottleFields() throws -> (amount: Volume?, milk: MilkType?) {
    let rawMilk = try decodeIfPresent(String.self, forKey: .milk)
    let amount = try volume()
    switch rawMilk {
    case nil: return (amount, nil)
    case "breast": return (amount, .breastMilk)
    case "formula": return (amount, .formula)
    default: throw CareEvent.Unsupported()
    }
  }
}

extension KeyedEncodingContainer where Key == EventKey {
  mutating func encodeDate(_ date: Date, forKey key: Key) throws {
    guard let millis = CareEvent.milliseconds(date) else {
      throw EncodingError.invalidValue(
        date,
        .init(
          codingPath: codingPath + [key], debugDescription: "Date outside Unix millisecond range"))
    }
    try encode(millis, forKey: key)
  }

  mutating func encodeVolume(_ volume: Volume?) throws {
    guard let volume else { return }
    try encode(volume.value, forKey: .amountValue)
    try encode(volume.unit == .milliliters ? "ml" : "floz", forKey: .amountUnit)
  }

  mutating func encodeMilk(_ milk: MilkType?) throws {
    guard let milk else { return }
    try encode(milk == .breastMilk ? "breast" : "formula", forKey: .milk)
  }
}
