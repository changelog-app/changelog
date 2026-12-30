import Foundation
import Testing

@testable import Core

struct TrendsPeriodTests {
  private let calendar = trendsCalendar("UTC")
  private var now: Date { date(12, 1, 9) }

  private func date(_ month: Int, _ day: Int, _ hour: Int = 0, year: Int = 2026) -> Date {
    trendsDate(month, day, hour, 0, calendar, year: year)
  }

  private func shown(_ navigation: TrendsNavigation) -> TrendsPeriod {
    navigation.period(now: now, calendar: calendar)
  }

  private func selected(_ navigation: TrendsNavigation) -> Date? {
    navigation.selectedDay(now: now, calendar: calendar)
  }

  @Test func weeksStartOnTheLocalFirstWeekday() {
    let monday = TrendsPeriod(.week, containing: date(11, 5, 23), calendar: calendar)
    #expect(monday.start == date(11, 2))
    #expect(monday.end == date(11, 9))
    #expect(monday.days.count == 7)
    let sunday = TrendsPeriod(
      .week, containing: date(11, 5), calendar: trendsCalendar("UTC", firstWeekday: 1))
    #expect(sunday.start == date(11, 1))
  }

  @Test func monthsHaveTheirOwnLength() {
    for (year, month, count) in [(2026, 2, 28), (2028, 2, 29), (2026, 11, 30), (2026, 12, 31)] {
      let period = TrendsPeriod(
        .month, containing: date(month, 15, year: year), calendar: calendar)
      #expect(period.days.count == count)
      #expect(period.start == date(month, 1, year: year))
    }
    let pacific = trendsCalendar("America/Los_Angeles")
    let march = TrendsPeriod(
      .month, containing: trendsDate(3, 15, 0, 0, pacific), calendar: pacific)
    #expect(march.days.count == 31)
    #expect(march.days.allSatisfy { pacific.startOfDay(for: $0) == $0 })
  }

  @Test func opensOnThisWeekOfFeedingAndStopsThere() {
    var navigation = TrendsNavigation()
    #expect(navigation.category == .feeding)
    #expect(shown(navigation).start == date(11, 30))
    #expect(!navigation.canMoveForward(now: now, calendar: calendar))
    navigation.move(by: 1, now: now, calendar: calendar)
    #expect(shown(navigation).start == date(11, 30))
    navigation.move(by: -1, now: now, calendar: calendar)
    #expect(shown(navigation).start == date(11, 23))
    #expect(navigation.canMoveForward(now: now, calendar: calendar))
    navigation.move(by: 1, now: now, calendar: calendar)
    // Back at the current week it follows today.
    #expect(navigation.period(now: date(12, 8), calendar: calendar).start == date(12, 7))
  }

  @Test func anotherCategoryKeepsThePeriodAndDropsTheDay() {
    var navigation = TrendsNavigation()
    navigation.select(date(11, 5), now: now, calendar: calendar)
    #expect(selected(navigation) == date(11, 5))
    navigation.show(.feeding)
    #expect(selected(navigation) == date(11, 5))
    navigation.show(.pumping)
    #expect(shown(navigation).start == date(11, 2))
    #expect(selected(navigation) == nil)
  }

  @Test func spanKeepsTheChosenDayThenTodayThenTheFirstDate() {
    var chosen = TrendsNavigation()
    chosen.select(date(11, 5), now: now, calendar: calendar)
    chosen.show(.month, now: now, calendar: calendar)
    #expect(shown(chosen).start == date(11, 1))
    #expect(selected(chosen) == nil)
    chosen.show(.week, now: now, calendar: calendar)
    #expect(shown(chosen).start == date(10, 26))

    var current = TrendsNavigation()
    current.show(.month, now: now, calendar: calendar)
    #expect(shown(current).start == date(12, 1))
    current.show(.week, now: now, calendar: calendar)
    #expect(shown(current).start == date(11, 30))
  }

  @Test func movingDropsTheDay() {
    var navigation = TrendsNavigation()
    navigation.select(date(11, 5), now: now, calendar: calendar)
    navigation.move(by: -1, now: now, calendar: calendar)
    #expect(shown(navigation).start == date(10, 26))
    #expect(selected(navigation) == nil)
  }

  @Test func daysToComeCannotBeChosen() {
    var navigation = TrendsNavigation()
    navigation.select(date(12, 2), now: now, calendar: calendar)
    #expect(selected(navigation) == nil)
    navigation.step(by: 1, now: now, calendar: calendar)
    #expect(selected(navigation) == date(11, 30))
    for _ in 0..<3 { navigation.step(by: 1, now: now, calendar: calendar) }
    #expect(selected(navigation) == date(12, 1))
    navigation.select(nil, now: now, calendar: calendar)
    navigation.step(by: -1, now: now, calendar: calendar)
    #expect(selected(navigation) == date(12, 1))
  }

  @Test func anotherTimeZoneKeepsTheDate() {
    var navigation = TrendsNavigation()
    navigation.select(date(11, 5), now: now, calendar: calendar)
    let pacific = trendsCalendar("America/Los_Angeles")
    let day = navigation.selectedDay(now: now, calendar: pacific)
    #expect(day == trendsDate(11, 5, 0, 0, pacific))
  }

  @Test func allTimeRunsFromItsStartThroughToday() {
    func days(since start: Date?) -> [Date] {
      TrendsPeriod(since: start, through: now, calendar: calendar).days
    }
    let today = [date(12, 1)]
    for start in [nil, date(12, 1, 8), date(12, 9)] { #expect(days(since: start) == today) }
    let some = days(since: date(11, 6, 15))
    #expect(some.count == 26)
    #expect(some.first == date(11, 6))
    #expect(some.last == today[0])
  }

  /// A partner in a time zone ahead can save a birth date that hasn't begun here.
  @Test func theFirstDayToChooseIsNeverAfterToday() {
    var navigation = TrendsNavigation()
    navigation.show(.growth)
    func earliest(since: Date?) -> Date? {
      navigation.earliestDay(now: now, calendar: calendar, since: since)
    }
    #expect(earliest(since: date(8, 6)) == nil)
    navigation.show(.allTime, now: now, calendar: calendar)
    #expect(earliest(since: date(8, 6)) == date(8, 6))
    for since in [nil, date(12, 2)] { #expect(earliest(since: since) == date(12, 1)) }
  }

  @Test func allTimeStaysInGrowthAndHasNoNeighbors() {
    var navigation = TrendsNavigation()
    navigation.show(.allTime, now: now, calendar: calendar)
    #expect(navigation.span == .week)
    navigation.show(.month, now: now, calendar: calendar)
    navigation.show(.growth)
    let since = date(8, 6)
    navigation.show(.allTime, now: now, calendar: calendar, since: since)
    navigation.move(by: -1, now: now, calendar: calendar)
    let all = navigation.period(now: now, calendar: calendar, since: since)
    #expect(all.start == since)
    #expect(!navigation.canMoveForward(now: now, calendar: calendar))

    navigation.show(.diapers)
    #expect(navigation.span == .month)
    navigation.show(.growth)
    #expect(navigation.span == .month)
  }

  @Test func aDayOfAllTimeOpensItsWeek() {
    var navigation = TrendsNavigation()
    navigation.show(.growth)
    let since = date(8, 6)
    navigation.show(.allTime, now: now, calendar: calendar, since: since)
    navigation.select(date(9, 9), now: now, calendar: calendar)
    #expect(navigation.span == .allTime)
    #expect(navigation.selectedDay(now: now, calendar: calendar, since: since) == date(9, 9))
    navigation.show(.week, now: now, calendar: calendar, since: since)
    #expect(shown(navigation).contains(date(9, 9)))
  }
}
