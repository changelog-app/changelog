import Foundation
import Testing

@testable import Core

struct TrendsTests {
  private let calendar = trendsCalendar("UTC")

  private func date(_ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
    trendsDate(month, day, hour, minute, calendar)
  }

  private func day(_ month: Int, _ day: Int) -> Date { calendar.startOfDay(for: date(month, day)) }

  private func trends(_ events: [CareEvent], calendar: Calendar? = nil) -> Trends {
    Trends(entries: Timeline(events: events).entries, calendar: calendar ?? self.calendar)
  }

  private func bottle(_ date: Date, _ amount: Double?, _ milk: MilkType?) -> CareEvent {
    let volume = amount.map { Volume(value: $0, unit: .milliliters) }
    return CareEvent(date: date, kind: .bottle(amount: volume, milk: milk))
  }

  @Test func bottlesSumByMilkAndKeepMissingAmountsApart() {
    let trends = trends([
      bottle(date(11, 5, 7), 180, .breastMilk), bottle(date(11, 5, 9), 60, .formula),
      bottle(date(11, 5, 11), 30, nil), bottle(date(11, 5, 13), nil, .formula),
      bottle(date(11, 6), nil, nil),
      CareEvent(date: date(11, 5, 14), kind: .note("Not a feed")),
    ])
    let known = trends.values(on: day(11, 5))
    #expect(known.breastMilk == 180)
    #expect(known.formula == 60)
    #expect(known.unknownMilk == 30)
    #expect(known.bottleVolume == 270)
    #expect(known.bottles == 4)
    #expect(known.bottlesWithoutAmount == 1)
    let alone = trends.values(on: day(11, 6))
    #expect(alone.bottleVolume == 0)
    #expect(alone.bottlesWithoutAmount == 1)
    let week = trends.values(in: TrendsPeriod(.week, containing: date(11, 5), calendar: calendar))
    #expect(week.bottleVolume == 270)
    #expect(week.bottlesWithoutAmount == 2)
    #expect(trends.entries(.feeding, on: day(11, 5)).count == 4)
  }

  @Test func mixedDiapersCountOnce() {
    let kinds: [DiaperKind] = [.wet, .wet, .dirty, .mixed]
    let events = kinds.enumerated().map { index, kind in
      CareEvent(date: date(11, 5, index), kind: .diaper(kind))
    }
    let values = trends(events).values(on: day(11, 5))
    let counts: [Int] = [values.wet, values.dirty, values.mixed, values.diapers]
    #expect(counts == [2, 1, 1, 4])
  }

  @Test func sessionsCountOnTheirStartDayAndTimersNowhere() {
    let nursing = CareEvent(date: date(11, 5, 23, 50), kind: .nursingStart(side: .left))
    let pumped = Volume(value: 90, unit: .milliliters)
    let trends = trends([
      nursing, CareEvent(date: date(11, 6, 0, 20), kind: .nursingStop(startID: nursing.id)),
      CareEvent(date: date(11, 7, 0, 10), kind: .pump(amount: pumped, duration: 1200)),
      CareEvent(date: date(11, 8, 9), kind: .pump(amount: nil, duration: nil)),
      CareEvent(date: date(11, 9, 8), kind: .nursingStart(side: .right)),
      CareEvent(date: date(11, 9, 9), kind: .pumpStart),
    ])
    let nursed = trends.values(on: day(11, 5))
    #expect(nursed.nursingSessions == 1)
    #expect(nursed.bottleVolume == 0)
    #expect(nursed.bottlesWithoutAmount == 0)
    #expect(trends.values(on: day(11, 6)).nursingSessions == 0)
    #expect(trends.values(on: day(11, 6)).pumped == 90)
    #expect(trends.values(on: day(11, 7)) == TrendsValues())
    #expect(trends.values(on: day(11, 8)).pumpsWithoutAmount == 1)
    #expect(trends.values(on: day(11, 9)) == TrendsValues())
    #expect(trends.entries(.feeding, on: day(11, 9)).isEmpty)
    #expect(trends.entries(.pumping, on: day(11, 9)).isEmpty)
  }

  @Test func shortAndLongDaysKeepTheirEntries() {
    let pacific = trendsCalendar("America/Los_Angeles", firstWeekday: 1)
    for (month, number, hours) in [(3, 8, 23.0), (11, 1, 25)] {
      let start = pacific.startOfDay(for: trendsDate(month, number, 12, 0, pacific))
      let next = start + hours * 3600
      let trends = trends(
        [start, next - 60, next].map { bottle($0, 50, .formula) }, calendar: pacific)
      #expect(trends.values(on: start).bottleVolume == 100)
      #expect(trends.values(on: next).bottleVolume == 50)
      let week = TrendsPeriod(.week, containing: start, calendar: pacific)
      #expect(week.days.count == 7)
      #expect(week.days[1] == next)
    }
  }

  @Test func anotherTimeZoneMovesEntriesToItsDays() throws {
    let events = [bottle(date(11, 5, 23), 50, .formula)]
    let tokyo = trendsCalendar("Asia/Tokyo")
    #expect(trends(events).values(on: day(11, 5)).bottles == 1)
    let start = try #require(trends(events, calendar: tokyo).logStart)
    #expect(tokyo.component(.day, from: start) == 6)
    #expect(trends(events, calendar: tokyo).values(on: start).bottles == 1)
  }

  @Test func logStartsWithTheFirstRecordOfAnyKind() {
    #expect(trends([]).logStart == nil)
    #expect(!trends([]).isBeforeLog(day(11, 1)))
    let log = trends([
      CareEvent(date: date(10, 21, 15), kind: .note("First")), bottle(date(10, 23), 50, nil),
    ])
    #expect(log.logStart == day(10, 21))
    #expect(log.isBeforeLog(day(10, 20)))
    #expect(!log.isBeforeLog(day(10, 21)))
    #expect(!log.isBeforeLog(day(10, 22)))
  }

  @Test func entriesMatchCategoryAndDayNewestFirst() {
    let trends = trends([
      bottle(date(11, 5, 9), 60, .formula), CareEvent(date: date(11, 5, 10), kind: .diaper(.wet)),
      bottle(date(11, 5, 13), 70, .formula), bottle(date(11, 6, 9), 80, .formula),
    ])
    let feeds = trends.entries(.feeding, on: day(11, 5))
    #expect(feeds.map(\.value.date) == [date(11, 5, 13), date(11, 5, 9)])
    #expect(trends.entries(.diapers, on: day(11, 5)).count == 1)
    #expect(trends.entries(.pumping, on: day(11, 5)).isEmpty)
  }

  @Test func readingsAreOldestFirstAndSkipMissingFields() {
    func growth(_ number: Int, _ measurement: GrowthMeasurement) -> CareEvent {
      CareEvent(date: date(11, number), kind: .growth(measurement))
    }
    let trends = trends([
      growth(9, GrowthMeasurement(weight: Weight(value: 5.05, unit: .kilograms))),
      growth(2, GrowthMeasurement(weight: Weight(value: 4.9, unit: .kilograms))),
      growth(19, GrowthMeasurement(length: Length(value: 57, unit: .centimeters))),
    ])
    let month = TrendsPeriod(.month, containing: date(11, 5), calendar: calendar)
    #expect(trends.readings(.weight, in: month).map(\.date) == [date(11, 2), date(11, 9)])
    #expect(trends.readings(.length, in: month).count == 1)
    #expect(trends.readings(.head, in: month).isEmpty)
    #expect(trends.values(in: month).measurements == 3)
  }

  @Test func correctionsChangeValuesAndRows() {
    let feed = bottle(date(11, 5), 60, .formula)
    let replacement = Entry.bottle(
      date: date(11, 6), amount: Volume(value: 90, unit: .milliliters), milk: .breastMilk)
    let edited = CareEvent(
      date: date(11, 6, 13), kind: .correction(entryID: feed.id, replacement: replacement))
    #expect(trends([feed]).values(on: day(11, 5)).formula == 60)
    let after = trends([feed, edited])
    #expect(after.values(on: day(11, 5)) == TrendsValues())
    #expect(after.values(on: day(11, 6)).breastMilk == 90)
    #expect(after.entries(.feeding, on: day(11, 6)).map(\.id) == [feed.id])
  }

  @Test func sixMonthsAddUpInUnderASecond() {
    let start = date(1, 1, 0)
    let volume = Volume(value: 60, unit: .milliliters)
    var entries: [TimelineEntry] = []
    for index in 0..<(182 * 30) {
      let time = start + Double(index) * 2880
      let value: Entry =
        index.isMultiple(of: 3)
        ? .diaper(date: time, kind: .wet) : .bottle(date: time, amount: volume, milk: .formula)
      entries.insert(TimelineEntry(id: UUID(), value: value), at: 0)
    }
    var trends = Trends(entries: [], calendar: calendar)
    let elapsed = ContinuousClock().measure {
      trends = Trends(entries: entries, calendar: calendar)
    }
    #expect(elapsed < .seconds(1))
    #expect(trends.values(on: start).formula == 1200)
    #expect(trends.values(on: start).wet == 10)
  }
}

func trendsCalendar(_ zone: String, firstWeekday: Int = 2) -> Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: zone)!
  calendar.firstWeekday = firstWeekday
  return calendar
}

func trendsDate(
  _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ calendar: Calendar, year: Int = 2026
) -> Date {
  calendar.date(
    from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}
