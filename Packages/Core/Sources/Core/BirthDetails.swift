import Foundation

public enum BabySex: String, Codable, CaseIterable, Sendable { case female, male }

/// A day on the calendar, without a time or time zone, so that it never moves.
public struct BirthDate: Codable, Comparable, Hashable, Sendable {
  public let year: Int
  public let month: Int
  public let day: Int

  private static let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }()

  /// The day of `date` in the calendar's time zone.
  public init(_ date: Date, calendar: Calendar) {
    let parts = Self.gregorian(calendar).dateComponents([.year, .month, .day], from: date)
    (year, month, day) = (parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  /// `2026-08-06`, as in backups and on the server.
  public init?(text: String) {
    let parts = text.split(separator: "-", omittingEmptySubsequences: false)
    guard text.utf8.count == 10, parts.map(\.utf8.count) == [4, 2, 2],
      text.utf8.allSatisfy({ (48...57).contains($0) || $0 == 45 }),
      let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]), year > 0,
      DateComponents(calendar: Self.utc, year: year, month: month, day: day).isValidDate
    else { return nil }
    (self.year, self.month, self.day) = (year, month, day)
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    guard let date = Self(text: try container.decode(String.self)) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date")
    }
    self = date
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(text)
  }

  public var text: String {
    func padded(_ value: Int, _ width: Int) -> String {
      String(repeating: "0", count: max(width - String(value).count, 0)) + String(value)
    }
    return "\(padded(year, 4))-\(padded(month, 2))-\(padded(day, 2))"
  }

  /// The start of this day in the calendar's time zone.
  public func start(in calendar: Calendar) -> Date {
    let gregorian = Self.gregorian(calendar)
    let parts = DateComponents(year: year, month: month, day: day)
    return gregorian.startOfDay(for: gregorian.date(from: parts) ?? .distantPast)
  }

  public func days(until other: BirthDate) -> Int {
    let distance = other.start(in: Self.utc).timeIntervalSince(start(in: Self.utc))
    return Int((distance / 86_400).rounded())
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
  }

  private static func gregorian(_ calendar: Calendar) -> Calendar {
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone
    return gregorian
  }
}

/// The last change of one field. Without a value the field was removed.
public struct BirthDetail<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
  public let id: UUID
  public let value: Value?
  public let stamp: CareEvent.HLC
  /// The removal this phone had seen when it saved the value. No other removal gives way to it.
  public let seen: UUID?

  public init(id: UUID = UUID(), value: Value?, stamp: CareEvent.HLC, seen: UUID? = nil) {
    self.id = id
    self.value = value
    self.stamp = stamp
    self.seen = seen
  }

  /// The removal a later change on this phone has seen.
  var removal: UUID? { value == nil ? id : seen }
}

/// A birth date and a sex, each changed on its own. Nil: never set.
public struct BirthDetails: Codable, Equatable, Sendable {
  public var birthDate: BirthDetail<BirthDate>?
  public var sex: BirthDetail<BabySex>?

  public init(birthDate: BirthDetail<BirthDate>? = nil, sex: BirthDetail<BabySex>? = nil) {
    self.birthDate = birthDate
    self.sex = sex
  }

  public var values: BirthDetailValues {
    BirthDetailValues(birthDate: birthDate?.value, sex: sex?.value)
  }

  /// Neither a value nor a removal.
  public var isUntouched: Bool { birthDate == nil && sex == nil }

  func overlaid(with changes: BirthDetails) -> BirthDetails {
    BirthDetails(birthDate: changes.birthDate ?? birthDate, sex: changes.sex ?? sex)
  }

  /// A new change, later than all this phone knows of.
  mutating func apply(_ change: BirthDetailChange, now: Date) {
    var clock = HybridClock(last: [birthDate?.stamp, sex?.stamp].compactMap(\.self).max() ?? .zero)
    let stamp = clock.tick(nowMs: Int64((now.timeIntervalSince1970 * 1000).rounded(.down)))
    switch change {
    case .birthDate(let value):
      birthDate = BirthDetail(
        value: value, stamp: stamp, seen: value.flatMap { _ in birthDate?.removal })
    case .sex(let value):
      sex = BirthDetail(value: value, stamp: stamp, seen: value.flatMap { _ in sex?.removal })
    }
  }
}

extension CareEvent.HLC {
  static let zero = Self(wall: 0, counter: 0)
}

public struct BirthDetailValues: Equatable, Sendable {
  public var birthDate: BirthDate?
  public var sex: BabySex?

  public init(birthDate: BirthDate? = nil, sex: BabySex? = nil) {
    self.birthDate = birthDate
    self.sex = sex
  }

  public var isEmpty: Bool { birthDate == nil && sex == nil }
}

/// Nil removes the field.
public enum BirthDetailChange: Equatable, Sendable {
  case birthDate(BirthDate?)
  case sex(BabySex?)
}

/// What the server holds for one log. Every write raises the revision; 0 means no row yet.
public struct BirthDetailsRow: Codable, Equatable, Sendable {
  public var details: BirthDetails
  public var revision: Int64

  public init(details: BirthDetails = BirthDetails(), revision: Int64 = 0) {
    self.details = details
    self.revision = revision
  }
}
