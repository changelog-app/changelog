import Foundation
import Testing

@testable import Core

struct WeightGainTests {
  private let calendar = trendsCalendar("UTC")

  private func weighing(
    _ date: Date, _ value: Double, _ unit: WeightUnit = .kilograms
  ) -> CareEvent {
    CareEvent(
      date: date, kind: .growth(GrowthMeasurement(weight: Weight(value: value, unit: unit))))
  }

  private func day(
    _ month: Int, _ day: Int, _ hour: Int = 9, in calendar: Calendar? = nil, year: Int = 2026
  ) -> Date {
    trendsDate(month, day, hour, 0, calendar ?? self.calendar, year: year)
  }

  private func gain(
    of event: CareEvent, in events: [CareEvent], _ calendar: Calendar? = nil
  ) -> WeightGain? {
    Trends(entries: Timeline(events: events).entries, calendar: calendar ?? self.calendar)
      .gain(of: event.id)
  }

  @Test func comparesWithTheNewestWeighingAWeekOlder() throws {
    let events = [
      weighing(day(8, 6), 3.2), weighing(day(10, 26), 5.2), weighing(day(12, 4), 6.2),
      weighing(day(12, 9), 6.3),
    ]
    let latest = try #require(gain(of: events[3], in: events))
    #expect(latest.gramsPerDay == 25)
    #expect(latest.since == day(10, 26))
    #expect(try #require(gain(of: events[1], in: events)).since == day(8, 6))
    #expect(gain(of: events[0], in: events) == nil)
  }

  @Test func aLossIsNegative() throws {
    let events = [weighing(day(8, 6), 3.4), weighing(day(8, 13), 3.2)]
    let loss = try #require(gain(of: events[1], in: events)).gramsPerDay
    #expect(abs(loss + 200.0 / 7) < 0.001)
  }

  /// Dates count, not hours: a week on the calendar is enough an hour short of it.
  @Test(arguments: [(1, 8, true), (2, 8, false)])
  func aWeekIsSevenCalendarDays(first: Int, second: Int, found: Bool) {
    let events = [weighing(day(9, first, 20), 4), weighing(day(9, second, 19), 4.2)]
    #expect((gain(of: events[1], in: events) != nil) == found)
  }

  /// The clocks change on November 1 in New York and on March 8.
  @Test func aClockChangeAddsNoDay() throws {
    let york = trendsCalendar("America/New_York")
    for (month, start) in [(10, 28), (3, 5)] {
      let first = day(month, start, 23, in: york)
      for (days, found) in [(6, false), (7, true)] {
        let later = york.date(byAdding: .day, value: days, to: first)!
        let events = [weighing(first, 4), weighing(york.startOfDay(for: later), 4.7)]
        let gain = gain(of: events[1], in: events, york)
        #expect((gain != nil) == found, "\(month) \(days)")
        if let gain { #expect(abs(gain.gramsPerDay - 100) < 0.001) }
      }
    }
  }

  @Test func daysFollowTheTimeZone() {
    let events = [weighing(day(9, 1, 23), 4), weighing(day(9, 8, 1), 4.2)]
    #expect(gain(of: events[1], in: events) != nil)
    // September 1 and 7 there.
    #expect(gain(of: events[1], in: events, trendsCalendar("America/New_York")) == nil)
  }

  @Test func severalOnOneDayCountInOrder() throws {
    let events = [
      weighing(day(9, 1, 8), 4), weighing(day(9, 1, 18), 4.1), weighing(day(9, 11, 8), 4.4),
      weighing(day(9, 11, 18), 4.5),
    ]
    let first = try #require(gain(of: events[2], in: events))
    let second = try #require(gain(of: events[3], in: events))
    #expect(abs(first.gramsPerDay - 30) < 0.001 && abs(second.gramsPerDay - 40) < 0.001)
    #expect(first.since == events[1].date && second.since == events[1].date)
  }

  private func edit(of event: CareEvent, _ replacement: Entry?) -> CareEvent {
    CareEvent(date: day(9, 22), kind: .correction(entryID: event.id, replacement: replacement))
  }

  @Test func aChangedOrRemovedEntryCountsAgain() throws {
    var events = [
      weighing(day(9, 1), 4), weighing(day(9, 11), 4.5), weighing(day(9, 21), 4.7),
    ]
    let lighter = GrowthMeasurement(weight: Weight(value: 4.4, unit: .kilograms))
    #expect(try abs(#require(gain(of: events[2], in: events)).gramsPerDay - 20) < 0.001)
    events.append(edit(of: events[1], .growth(date: day(9, 11), measurement: lighter)))
    #expect(try abs(#require(gain(of: events[2], in: events)).gramsPerDay - 30) < 0.001)
    events[3] = edit(of: events[1], nil)
    let left = try #require(gain(of: events[2], in: events))
    #expect(abs(left.gramsPerDay - 35) < 0.001 && left.since == day(9, 1))
  }

  @Test func unitsAndOtherMeasurementsChangeNothing() throws {
    let length = GrowthMeasurement(length: Length(value: 55, unit: .centimeters))
    let events = [
      weighing(day(9, 1), 4), CareEvent(date: day(9, 2), kind: .growth(length)),
      weighing(day(9, 11), 4.4 / 0.45359237, .pounds),
    ]
    #expect(try abs(#require(gain(of: events[2], in: events)).gramsPerDay - 40) < 0.001)
    #expect(gain(of: events[1], in: events) == nil)
  }
}
