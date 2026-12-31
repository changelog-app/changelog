import Foundation

/// One recorded weight, on its calendar day in the phone's time zone.
public struct Weighing: Equatable, Sendable {
  public let id: UUID
  public let date: Date
  let day: BirthDate
  let grams: Double
}

/// The measured change between two weighings, per calendar day.
public struct WeightGain: Equatable, Sendable {
  static let fewestDays = 7

  public let gramsPerDay: Double
  /// The older weighing.
  public let since: Date

  /// Nil: less than a week apart.
  init?(from older: Weighing, to newer: Weighing) {
    let days = older.day.days(until: newer.day)
    guard days >= Self.fewestDays else { return nil }
    gramsPerDay = (newer.grams - older.grams) / Double(days)
    since = older.date
  }
}

extension Trends {
  /// Compared with the newest weighing at least a week older, whatever period is on the screen.
  public func gain(of entry: UUID) -> WeightGain? {
    guard let index = weighings.lastIndex(where: { $0.id == entry }) else { return nil }
    let shown = weighings[index]
    return weighings[..<index].reversed().lazy
      .compactMap { WeightGain(from: $0, to: shown) }.first
  }
}
