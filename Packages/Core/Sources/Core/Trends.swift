import Foundation

public enum TrendsCategory: String, CaseIterable, Sendable {
  case feeding, diapers, pumping, growth
}

public enum TrendsGrowthField: String, CaseIterable, Sendable { case weight, length, head }

/// What was recorded on one day, or on several days together. Volumes in milliliters.
public struct TrendsValues: Equatable, Sendable {
  public private(set) var breastMilk = 0.0
  public private(set) var formula = 0.0
  public private(set) var unknownMilk = 0.0
  public private(set) var bottles = 0
  public private(set) var bottlesWithoutAmount = 0
  public private(set) var nursingSessions = 0
  public private(set) var wet = 0
  public private(set) var dirty = 0
  public private(set) var mixed = 0
  public private(set) var pumped = 0.0
  public private(set) var pumpSessions = 0
  public private(set) var pumpsWithoutAmount = 0
  public private(set) var measurements = 0

  public init() {}

  public var bottleVolume: Double { breastMilk + formula + unknownMilk }
  public var diapers: Int { wet + dirty + mixed }

  public func entryCount(_ category: TrendsCategory) -> Int {
    switch category {
    case .feeding: bottles + nursingSessions
    case .diapers: diapers
    case .pumping: pumpSessions
    case .growth: measurements
    }
  }

  fileprivate mutating func add(_ entry: Entry) {
    switch entry {
    case .bottle(_, let amount, let milk):
      bottles += 1
      guard let volume = amount?.value(in: .milliliters) else {
        bottlesWithoutAmount += 1
        return
      }
      switch milk {
      case .breastMilk: breastMilk += volume
      case .formula: formula += volume
      case nil: unknownMilk += volume
      }
    case .nursing: nursingSessions += 1
    case .diaper(_, .wet): wet += 1
    case .diaper(_, .dirty): dirty += 1
    case .diaper(_, .mixed): mixed += 1
    case .pump(_, let amount, _):
      pumpSessions += 1
      if let amount {
        pumped += amount.value(in: .milliliters)
      } else {
        pumpsWithoutAmount += 1
      }
    case .growth: measurements += 1
    case .note, .pumping: break
    }
  }

  fileprivate static func + (lhs: Self, rhs: Self) -> Self {
    var sum = lhs
    sum.breastMilk += rhs.breastMilk
    sum.formula += rhs.formula
    sum.unknownMilk += rhs.unknownMilk
    sum.bottles += rhs.bottles
    sum.bottlesWithoutAmount += rhs.bottlesWithoutAmount
    sum.nursingSessions += rhs.nursingSessions
    sum.wet += rhs.wet
    sum.dirty += rhs.dirty
    sum.mixed += rhs.mixed
    sum.pumped += rhs.pumped
    sum.pumpSessions += rhs.pumpSessions
    sum.pumpsWithoutAmount += rhs.pumpsWithoutAmount
    sum.measurements += rhs.measurements
    return sum
  }
}

public struct TrendsReading: Equatable, Identifiable, Sendable {
  public enum Quantity: Equatable, Sendable {
    case weight(Weight)
    case length(Length)
  }

  public let id: UUID
  public let date: Date
  public let quantity: Quantity
}

/// The log by day. Finished sessions belong to the day they started. Running timers don't count.
public struct Trends: Sendable {
  private struct Day {
    var values = TrendsValues()
    var entries: [TrendsCategory: [TimelineEntry]] = [:]
  }

  /// The day of the first record of any kind.
  public let logStart: Date?
  /// The day of the first measurement, whichever fields it has.
  public let firstMeasurement: Date?
  /// Every weight of the log, oldest first.
  public let weighings: [Weighing]
  private let days: [Date: Day]

  /// `entries` as `Timeline` sorts them, newest first.
  public init(entries: [TimelineEntry], calendar: Calendar) {
    var days: [Date: Day] = [:]
    var current: DateInterval?
    for entry in entries where !entry.value.isRunning {
      let date = entry.value.date
      if current.map({ $0.start <= date && date < $0.end }) != true {
        current = calendar.dateInterval(of: .day, for: date)
      }
      let start = current?.start ?? calendar.startOfDay(for: date)
      days[start, default: Day()].values.add(entry.value)
      if let category = entry.value.trendsCategory {
        days[start, default: Day()].entries[category, default: []].append(entry)
      }
    }
    self.days = days
    logStart = days.keys.min()
    firstMeasurement = days.filter { $0.value.values.measurements > 0 }.keys.min()
    weighings = entries.reversed().compactMap { entry in
      guard case .growth(let date, let measurement) = entry.value,
        let grams = measurement.weight?.value(in: .grams), grams > 0, grams.isFinite
      else { return nil }
      return Weighing(
        id: entry.id, date: date, day: BirthDate(date, calendar: calendar), grams: grams)
    }
  }

  public func isBeforeLog(_ day: Date) -> Bool { logStart.map { day < $0 } ?? false }

  public func values(on day: Date) -> TrendsValues { days[day]?.values ?? TrendsValues() }

  public func values(in period: TrendsPeriod) -> TrendsValues {
    period.days.reduce(TrendsValues()) { $0 + values(on: $1) }
  }

  /// Newest first.
  public func entries(_ category: TrendsCategory, on day: Date) -> [TimelineEntry] {
    days[day]?.entries[category] ?? []
  }

  /// Oldest first. Measurements without this field have no reading.
  public func readings(_ field: TrendsGrowthField, on day: Date) -> [TrendsReading] {
    entries(.growth, on: day).reversed().compactMap { entry in
      guard case .growth(let date, let measurement) = entry.value else { return nil }
      let quantity: TrendsReading.Quantity? =
        switch field {
        case .weight: measurement.weight.map { .weight($0) }
        case .length: measurement.length.map { .length($0) }
        case .head: measurement.headCircumference.map { .length($0) }
        }
      return quantity.map { TrendsReading(id: entry.id, date: date, quantity: $0) }
    }
  }

  public func readings(_ field: TrendsGrowthField, in period: TrendsPeriod) -> [TrendsReading] {
    period.days.flatMap { readings(field, on: $0) }
  }
}

extension Entry {
  fileprivate var trendsCategory: TrendsCategory? {
    switch self {
    case .bottle, .nursing: .feeding
    case .diaper: .diapers
    case .pump, .pumping: .pumping
    case .growth: .growth
    case .note: nil
    }
  }
}
