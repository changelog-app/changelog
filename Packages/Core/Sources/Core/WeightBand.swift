import Foundation

/// Where the weight may be from the last weighing to today: its percentile carried on, 5 % up and down.
/// An estimate. Only the shade in the growth chart may use it. Method and limits: ADR 0027.
public struct WeightBand: Equatable, Sendable {
  /// A value on the limit still counts. Never looser without new numbers.
  private enum Limit {
    static let age = 61...GrowthTable.lastDay
    static let firstGrams = 2_500.0
    static let weighings = 3
    /// Days since the last weighing, times this, stay within the age in days.
    static let ageShare = 7
    static let deviation = 0.1
    static let gramsAhead = 100.0
  }

  private static let spread = 0.05

  /// Low and high in grams for each day, from the day of the last weighing through today.
  public let days: [ClosedRange<Double>]

  /// `weighings` oldest first. Nil: one limit isn't met.
  init?(
    weighings: [Weighing], details: BirthDetailValues, table: GrowthTable, today: BirthDate
  ) {
    guard let birthDate = details.birthDate, let sex = details.sex,
      weighings.count >= Limit.weighings, let first = weighings.first, let last = weighings.last
    else { return nil }
    let previous = weighings[weighings.count - 2]
    let age = birthDate.days(until: today)
    let lastAge = birthDate.days(until: last.day)
    guard Limit.age.contains(age), first.grams >= Limit.firstGrams, lastAge <= age,
      (age - lastAge) * Limit.ageShare <= age, last.grams > previous.grams
    else { return nil }

    func carried(_ weighing: Weighing, to ages: ClosedRange<Int>) -> [Double]? {
      let measured = birthDate.days(until: weighing.day)
      guard
        let score = table.score(.weight, weighing.grams / 1000, sex: sex, day: measured)
      else { return nil }
      let values = ages.compactMap { table.row(.weight, sex: sex, day: $0)?.value(at: score) }
      return values.count == ages.count ? values.map { $0 * 1000 } : nil
    }
    guard let expected = carried(previous, to: lastAge...lastAge)?.first,
      abs(last.grams - expected) <= expected * Limit.deviation,
      let middle = carried(last, to: lastAge...age),
      middle[middle.count - 1] >= last.grams + Limit.gramsAhead
    else { return nil }
    days = middle.map { $0 * (1 - Self.spread)...$0 * (1 + Self.spread) }
  }
}

extension GrowthPercentiles {
  /// Calculated for each drawing of the chart, never saved.
  public func band(after weighings: [Weighing], now: Date) -> WeightBand? {
    WeightBand(
      weighings: weighings, details: BirthDetailValues(birthDate: birthDate, sex: sex),
      table: table, today: BirthDate(now, calendar: calendar))
  }
}
