import Foundation

public enum VolumeUnit: String, Codable, CaseIterable, Sendable {
  case milliliters, fluidOunces
}

public struct Volume: Codable, Equatable, Sendable {
  public let value: Double
  public let unit: VolumeUnit

  public init(value: Double, unit: VolumeUnit) {
    self.value = value
    self.unit = unit
  }
}

public enum Side: String, Codable, CaseIterable, Sendable {
  case left, right, both
}

public enum DiaperKind: String, Codable, CaseIterable, Sendable {
  case wet, dirty, mixed
}

public enum NoteText {
  public static let maxLength = 500

  public static func normalized(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty && trimmed.count <= maxLength ? trimmed : nil
  }
}

public enum MilkType: String, Codable, CaseIterable, Sendable {
  case breastMilk, formula
}

public struct CareEvent: Codable, Equatable, Identifiable, Sendable {
  public enum Kind: Codable, Equatable, Sendable {
    case bottle(amount: Volume?, milk: MilkType? = nil)
    case nursingStart(side: Side?)
    case nursingSwitch(startID: UUID, side: Side)
    case nursingStop(startID: UUID)
    case pumpStart
    case pumpStop(startID: UUID)
    case pumpAmount(stopID: UUID, amount: Volume)
    case pump(amount: Volume?, duration: TimeInterval?)
    case stopUndone(stopID: UUID)
    case diaper(DiaperKind)
    case growth(GrowthMeasurement)
    case note(String)
    case correction(entryID: UUID, replacement: Entry?)
  }

  public let id: UUID
  public let date: Date
  public let kind: Kind

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: container.decode(UUID.self, forKey: .id),
      date: container.decode(Date.self, forKey: .date),
      kind: container.decode(Kind.self, forKey: .kind))
  }

  public init(id: UUID = UUID(), date: Date = Date(), kind: Kind) {
    self.id = id
    self.date = date
    switch kind {
    case .note(let text):
      self.kind = .note(text.trimmingCharacters(in: .whitespacesAndNewlines))
    case .correction(let id, .note(let date, let text)):
      self.kind = .correction(
        entryID: id,
        replacement: .note(date: date, text: text.trimmingCharacters(in: .whitespacesAndNewlines)))
    default: self.kind = kind
    }
  }
}
