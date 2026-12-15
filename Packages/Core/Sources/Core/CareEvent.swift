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
    case correction(entryID: UUID, replacement: Entry?)
  }

  public let id: UUID
  public let date: Date
  public let kind: Kind

  public init(id: UUID = UUID(), date: Date = Date(), kind: Kind) {
    self.id = id
    self.date = date
    self.kind = kind
  }
}
