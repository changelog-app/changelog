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

  public func value(in unit: VolumeUnit) -> Double {
    guard self.unit != unit else { return value }
    let millilitersPerUSFluidOunce = 29.5735295625
    return unit == .milliliters
      ? value * millilitersPerUSFluidOunce : value / millilitersPerUSFluidOunce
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
    case correction(entryID: UUID, replacement: Entry?, observed: [UUID] = [])
  }

  public struct HLC: Codable, Equatable, Sendable {
    public let wall: Int64
    public let counter: Int64

    public init(wall: Int64, counter: Int64) {
      self.wall = wall
      self.counter = counter
    }
  }

  public struct Unsupported: Error {}

  public let id: UUID
  public let date: Date
  public let kind: Kind
  public let by: UUID?  // swiftlint:disable:this identifier_name
  public let hlc: HLC

  public init(
    id: UUID = UUID(), date: Date = Date(), kind: Kind, by caregiver: UUID? = nil, hlc: HLC? = nil
  ) {
    self.init(
      storedID: id, date: Self.roundedDate(date), kind: Self.normalized(kind, roundDates: true),
      by: caregiver, hlc: hlc)
  }

  init(legacyID: UUID, date: Date, kind: Kind) {
    self.init(
      storedID: legacyID, date: date, kind: Self.normalized(kind, roundDates: false), by: nil,
      hlc: nil)
  }

  init(storedID: UUID, date: Date, kind: Kind, by caregiver: UUID?, hlc: HLC?) {
    self.id = storedID
    self.date = date
    self.kind = kind
    self.by = caregiver
    self.hlc = hlc ?? HLC(wall: Self.milliseconds(date) ?? 0, counter: 0)
  }

  /// A correction lists what its author had seen of the entry. After many side switches the list
  /// doesn't fit one line. Empty means everything stamped earlier: here, the same events.
  public static func correction(
    id: UUID = UUID(), of entryID: UUID, to replacement: Entry?, seeing events: [CareEvent],
    date: Date = Date(), by author: UUID? = nil
  ) -> CareEvent {
    func observing(_ seen: [UUID]) -> CareEvent {
      CareEvent(
        id: id, date: date,
        kind: .correction(entryID: entryID, replacement: replacement, observed: seen), by: author)
    }
    let full = observing(Timeline.observedIDs(for: entryID, in: events))
    // Leave room for the author and the clock, which can come later.
    let bytes = (try? JSONEncoder().encode(full).count) ?? 0
    return bytes > Journal.maximumLineBytes - 128 ? observing([]) : full
  }

  /// Content equality. Excludes `hlc`: the journal stamps it on append, so the caller's copy
  /// differs. Merge compares `hlc` separately; stored bytes are verified exactly.
  public static func == (lhs: CareEvent, rhs: CareEvent) -> Bool {
    lhs.id == rhs.id && lhs.date == rhs.date && lhs.kind == rhs.kind && lhs.by == rhs.by
  }

  func stamped(_ hlc: HLC) -> CareEvent {
    CareEvent(storedID: id, date: date, kind: kind, by: by, hlc: hlc)
  }

  static func milliseconds(_ date: Date) -> Int64? {
    Int64(exactly: (date.timeIntervalSince1970 * 1000).rounded())
  }

  static func roundedDate(_ date: Date) -> Date {
    // Encoding rejects out-of-range dates.
    guard let millis = milliseconds(date) else { return date }
    return Date(timeIntervalSince1970: Double(millis) / 1000)
  }

  static func roundedEntry(_ entry: Entry) -> Entry {
    switch entry {
    case .bottle(let date, let amount, let milk):
      .bottle(date: roundedDate(date), amount: amount, milk: milk)
    case .diaper(let date, let kind): .diaper(date: roundedDate(date), kind: kind)
    case .nursing(let start, let end, let side):
      .nursing(start: roundedDate(start), end: end.map(roundedDate), side: side)
    case .pumping(let start): .pumping(start: roundedDate(start))
    case .pump(let end, let amount, let duration):
      .pump(end: roundedDate(end), amount: amount, duration: duration)
    case .growth(let date, let measurement):
      .growth(date: roundedDate(date), measurement: measurement)
    case .note(let date, let text): .note(date: roundedDate(date), text: text)
    }
  }

  private static func normalized(_ kind: Kind, roundDates: Bool) -> Kind {
    switch kind {
    case .note(let text):
      return .note(text.trimmingCharacters(in: .whitespacesAndNewlines))
    case .correction(let id, var replacement, let observed):
      if roundDates { replacement = replacement.map(roundedEntry) }
      if case .note(let date, let text) = replacement {
        replacement = .note(date: date, text: text.trimmingCharacters(in: .whitespacesAndNewlines))
      }
      return .correction(entryID: id, replacement: replacement, observed: observed)
    default: return kind
    }
  }
}
