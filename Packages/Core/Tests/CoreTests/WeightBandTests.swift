import Foundation
import Testing

@testable import Core

/// Every limit from both sides. A girl born August 6, 2026, unless a test says otherwise.
struct WeightBandTests {
  private let table: GrowthTable
  private let birth = BirthDate(text: "2026-08-06")!
  private let calendar = trendsCalendar("UTC")

  init() throws {
    let repository = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    table = try GrowthTable(
      csv: Data(contentsOf: repository.appendingPathComponent("App/WHOGrowth/who-by-day.csv")))
  }

  /// Noon on this day of life.
  private func date(age: Int) -> Date {
    calendar.date(byAdding: .day, value: age, to: birth.start(in: calendar))! + 12 * 3600
  }

  private func event(
    _ date: Date, grams: Double, unit: WeightUnit = .grams
  ) -> CareEvent {
    let weight = Weight(value: grams, unit: .grams)
    return CareEvent(
      date: date,
      kind: .growth(
        GrowthMeasurement(weight: Weight(value: weight.value(in: unit), unit: unit))))
  }

  /// The way of the app: from entries through the log's percentiles.
  private func band(
    _ events: [CareEvent], now: Date, _ calendar: Calendar? = nil,
    details: BirthDetailValues? = nil
  ) -> WeightBand? {
    let calendar = calendar ?? self.calendar
    let entries = Timeline(events: events).entries
    return GrowthPercentiles(
      table: table, details: details ?? BirthDetailValues(birthDate: birth, sex: .female),
      entries: entries, calendar: calendar
    )?.band(after: Trends(entries: entries, calendar: calendar).weighings, now: now)
  }

  /// Weights by day of life, with noon at `today`.
  private func band(_ weights: [(age: Int, grams: Double)], today: Int) -> WeightBand? {
    band(weights.map { event(date(age: $0.age), grams: $0.grams) }, now: date(age: today))
  }

  /// The weight of the same score at another age.
  private func carried(_ grams: Double, from age: Int, to other: Int) throws -> Double {
    let score = try #require(table.score(.weight, grams / 1000, sex: .female, day: age))
    return try #require(table.row(.weight, sex: .female, day: other)).value(at: score) * 1000
  }

  private let example: [(age: Int, grams: Double)] = [(0, 3200), (81, 5200), (125, 6300)]

  private func middle(_ day: ClosedRange<Double>) -> Double {
    (day.lowerBound + day.upperBound) / 2
  }

  @Test func theExampleOfThePlan() throws {
    let expected = try carried(5200, from: 81, to: 125)
    #expect(abs(expected - 6010) < 10)
    #expect(abs(6300 / expected - 1.049) < 0.001)
    let band = try #require(band(example, today: 140))
    #expect(band.days.count == 16)
    #expect(abs(middle(band.days[0]) - 6300) < 0.001)
    let today = try #require(band.days.last)
    #expect(abs(middle(today) - 6535) < 2)
    #expect(abs(today.lowerBound - 6208) < 2 && abs(today.upperBound - 6862) < 2)
  }

  @Test func ageLimits() throws {
    #expect(band([(0, 3200), (40, 4300), (52, 4700)], today: 60) == nil)
    #expect(band([(0, 3200), (40, 4300), (53, 4700)], today: 61) != nil)
    let old = [(0, 3200.0), (500, 10_000), (640, 11_000)].map { (age: $0.0, grams: $0.1) }
    #expect(band(old, today: 730) != nil)
    #expect(band(old, today: 731) == nil)
  }

  @Test func firstWeight() {
    #expect(band([(0, 2499)] + example.dropFirst(), today: 140) == nil)
    #expect(band([(0, 2500)] + example.dropFirst(), today: 140) != nil)
  }

  /// 20 days × 7 = 140.
  @Test func daysSinceTheLastWeighing() throws {
    let last = try carried(5200, from: 81, to: 120)
    #expect(band([(0, 3200), (81, 5200), (120, last)], today: 140) != nil)
    let earlier = try carried(5200, from: 81, to: 119)
    #expect(band([(0, 3200), (81, 5200), (119, earlier)], today: 140) == nil)
  }

  @Test func threeWeighings() {
    #expect(band(Array(example.dropFirst()), today: 140) == nil)
    #expect(band(example, today: 140) != nil)
  }

  @Test func higherThanTheOneBefore() {
    #expect(band([(0, 3200), (120, 6300), (125, 6300)], today: 140) == nil)
    #expect(band([(0, 3200), (120, 6300), (125, 6301)], today: 140) != nil)
  }

  @Test(arguments: [(0.901, true), (0.899, false), (1.099, true), (1.101, false)])
  func tenPercentAroundTheOneBefore(share: Double, found: Bool) throws {
    let last = try carried(5200, from: 81, to: 125) * share
    #expect((band([(0, 3200), (81, 5200), (125, last)], today: 140) != nil) == found)
  }

  @Test func hundredGramsAhead() throws {
    // The weight on day 700 that is `ahead` grams more on day 715.
    func last(ahead: Double) throws -> Double {
      var (low, high) = (7_000.0, 16_000.0)
      for _ in 0..<60 {
        let half = (low + high) / 2
        if try carried(half, from: 700, to: 715) - half < ahead { low = half } else { high = half }
      }
      return high
    }
    for (ahead, found) in [(99.9, false), (100.0001, true)] {
      let grams = try last(ahead: ahead)
      let before = try carried(grams, from: 700, to: 650)
      let band = band([(0, 3200), (650, before), (700, grams)], today: 715)
      #expect((band != nil) == found, "\(ahead)")
    }
  }

  @Test func needsBirthDateAndSex() {
    let events = example.map { event(date(age: $0.age), grams: $0.grams) }
    for details in [
      BirthDetailValues(sex: .female), BirthDetailValues(birthDate: birth), BirthDetailValues(),
    ] {
      #expect(band(events, now: date(age: 140), details: details) == nil)
    }
  }

  @Test func impossibleOrFutureWeighings() {
    #expect(band([(0, 3200), (81, 52_000), (125, 63_000)], today: 140) == nil)
    #expect(band([(0, 3200), (81, 900), (125, 6300)], today: 140) == nil)
    #expect(band([(-3, 3200), (-1, 3300), (125, 6300)], today: 140) == nil)
    #expect(band(example + [(141, 6600)], today: 140) == nil)
    #expect(band([(0, 3200), (81, 5200), (125, 6300)], today: 124) == nil)
  }

  @Test func theLaterOfOneDayCounts() throws {
    let noon = date(age: 125)
    let events = [
      event(date(age: 0), grams: 3200), event(date(age: 81), grams: 5200),
      event(noon, grams: 6200), event(noon + 3600, grams: 6300),
    ]
    let band = try #require(band(events, now: date(age: 140)))
    #expect(abs(middle(band.days[0]) - 6300) < 0.001)
    // The same three without the first: three weighings on two days still count.
    #expect(self.band(Array(events.dropFirst()), now: date(age: 140)) != nil)
  }

  @Test func aChangedOrRemovedEntryCountsAgain() throws {
    let events = example.map { event(date(age: $0.age), grams: $0.grams) }
    let now = date(age: 140)
    let before = try #require(band(events, now: now))
    let lighter = GrowthMeasurement(weight: Weight(value: 6200, unit: .grams))
    func edit(_ replacement: Entry?) -> CareEvent {
      CareEvent(date: now, kind: .correction(entryID: events[2].id, replacement: replacement))
    }
    let changed = edit(.growth(date: events[2].date, measurement: lighter))
    let removed = edit(nil)
    let after = try #require(band(events + [changed], now: now))
    #expect(abs(middle(before.days[0]) - 6300) < 0.001)
    #expect(abs(middle(after.days[0]) - 6200) < 0.001)
    #expect(band(events + [removed], now: now) == nil)
  }

  @Test func theTimeZoneCanTakeItAway() {
    // One hour into day 61 in UTC, still day 60 in New York.
    let events = [(0, 3200.0), (40, 4300), (53, 4700)].map {
      event(date(age: $0.0), grams: $0.1)
    }
    let now = date(age: 61) - 11 * 3600
    #expect(band(events, now: now) != nil)
    #expect(band(events, now: now, trendsCalendar("America/New_York")) == nil)
  }

  @Test func theNextDayMovesOnAndEndsIt() throws {
    let events = example.map { event(date(age: $0.age), grams: $0.grams) }
    let late = date(age: 140) + 11 * 3600
    let today = try #require(band(events, now: late))
    let tomorrow = try #require(band(events, now: late + 7200))
    #expect(tomorrow.days.dropLast() == today.days[...])
    // Day 145: 20 × 7 = 140. Day 146: 21 × 7 = 147.
    #expect(band(events, now: date(age: 145)) != nil)
    #expect(band(events, now: date(age: 146)) == nil)
  }

  @Test func poundsGiveTheSameBand() throws {
    let now = date(age: 140)
    let grams = try #require(band(example, today: 140))
    let pounds = try #require(
      band(example.map { event(date(age: $0.age), grams: $0.grams, unit: .pounds) }, now: now))
    for (left, right) in zip(grams.days, pounds.days) {
      #expect(abs(left.lowerBound - right.lowerBound) < 0.01)
      #expect(abs(left.upperBound - right.upperBound) < 0.01)
    }
  }
}
