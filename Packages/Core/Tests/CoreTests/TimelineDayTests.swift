import Foundation
import Testing

@testable import Core

struct TimelineDayTests {
  private let calendar = Calendar(identifier: .gregorian).withTimeZone(
    TimeZone(secondsFromGMT: 0)!)

  private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    calendar.date(
      from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
  }

  private func bottle(_ time: Date) -> TimelineEntry {
    TimelineEntry(id: UUID(), value: .bottle(date: time, amount: nil))
  }

  @Test func tonightOwnsRowsWhileCalendarLineKeepsItsMarks() throws {
    let before = bottle(date(14, 19, 59))
    let boundary = bottle(date(14, 20))
    let after = TimelineEntry(
      id: UUID(), value: .nursing(start: date(15, 1), end: nil, side: .left))
    let end = bottle(date(15, 8))
    let entries = [after, end, boundary, before]
    let days = TimelineDays.group(entries, now: date(15, 5, 59), calendar: calendar)
    let tonight = try #require(days.first)
    #expect(tonight.isTonight)
    #expect(tonight.window == date(14, 20)..<date(15, 8))
    #expect(tonight.rows.map(\.id) == [after.id, boundary.id])
    #expect(tonight.summary(runningIDs: [after.id]) == "2 feeds, 0 diapers, 1 in progress.")
    let model = DayLineModel(window: tonight.window, entries: tonight.marks, runningIDs: [after.id])
    #expect(model.lastFeed == boundary.value.date)
    let yesterday = try #require(days.last)
    #expect(yesterday.rows.map(\.id) == [before.id])
    #expect(yesterday.marks.map(\.id) == [boundary.id, before.id])
    #expect(Set(days.flatMap(\.rows).map(\.id)) == Set(entries.map(\.id)))
    #expect(days.flatMap(\.rows).count == entries.count)

    for now in [date(15, 6), date(14, 19, 59), date(14, 8)] {
      #expect(TimelineDays.group(entries, now: now, calendar: calendar).first?.isTonight == false)
    }
    #expect(
      TimelineDays.group(entries, now: date(14, 20), calendar: calendar).first?.isTonight == true)
  }

  @Test func aPumpBelongsToTheDayItStarted() throws {
    let pump = TimelineEntry(
      id: UUID(), value: .pump(end: date(15, 0, 10), amount: nil, duration: 1200))
    let days = TimelineDays.group([pump], now: date(15, 10), calendar: calendar)
    #expect(days.map { $0.rows.map(\.id) } == [[], [pump.id]])
    #expect(days.last?.window.contains(date(14, 23, 50)) == true)
  }

  @Test func emptyCurrentDayAppearsOnlyWithHistory() throws {
    #expect(TimelineDays.group([], now: date(15, 10), calendar: calendar).isEmpty)
    let days = TimelineDays.group([bottle(date(14, 10))], now: date(15, 10), calendar: calendar)
    let current = try #require(days.first)
    #expect(current.isCurrent)
    #expect(current.rows.isEmpty)
    #expect(current.marks.isEmpty)
  }

  private func daily(_ count: Int) throws -> [TimelineEntry] {
    try (0..<count).map {
      bottle(try #require(calendar.date(byAdding: .day, value: -$0, to: date(15, 9))))
    }
  }

  @Test func firstWindowReadsTheSameForAMonthAndTwoYears() throws {
    let window = TimelineWindow(now: date(15, 10), calendar: calendar)
    #expect(window.start == date(2, 0))
    for count in [30, 730] {
      let entries = try daily(count)
      let loaded = window.loaded(from: entries)
      #expect(loaded.entries == Array(entries.prefix(14)))
      #expect(loaded.older == entries[14])
      #expect(loaded.readCount == 15)
    }
  }

  @Test func addingDaysSkipsGapsAndEndsWithTheLog() throws {
    let entries = [bottle(date(15, 9)), bottle(date(2, 0)), bottle(date(-60, 9))]
    var window = TimelineWindow(now: date(15, 10), calendar: calendar)
    let older = try #require(window.loaded(from: entries).older)
    #expect(older == entries[2])
    window.add(older, calendar: calendar)
    #expect(window.start == date(-73, 0))
    #expect(window.loaded(from: entries).entries == entries)
    #expect(window.loaded(from: entries).older == nil)

    window.letGo(now: date(15, 23), calendar: calendar)
    #expect(window.start == date(2, 0))
    window.letGo(now: date(14, 23), calendar: calendar)
    #expect(window.start == date(2, 0))
    window.letGo(now: date(16, 1), calendar: calendar)
    #expect(window.start == date(3, 0))
  }

  @Test func quietFortnightLoadsTheLastEntriesAtOnce() {
    let running = TimelineEntry(
      id: UUID(), value: .nursing(start: date(15, 9), end: nil, side: .left))
    let last = bottle(date(-10, 9))
    let window = TimelineWindow(now: date(15, 10), calendar: calendar)
    for entries in [[last], [running, last]] {
      let filled = window.filled(from: entries, calendar: calendar)
      #expect(filled.start == date(-23, 0))
      #expect(filled.loaded(from: entries).entries == entries)
    }
    #expect(window.filled(from: [running], calendar: calendar) == window)
    #expect(window.filled(from: [], calendar: calendar) == window)
  }

  @Test func runningSessionWaitsForItsDayAndHidesNoOtherEntry() throws {
    let running = TimelineEntry(
      id: UUID(), value: .nursing(start: date(1, 9), end: nil, side: .left))
    let entries = [running, bottle(date(15, 9)), bottle(date(1, 8))]
    var window = TimelineWindow(now: date(15, 10), calendar: calendar)
    #expect(window.loaded(from: entries).entries == [entries[1]])
    window.add(try #require(window.loaded(from: entries).older), calendar: calendar)
    #expect(window.loaded(from: entries).entries == entries)
  }

  @Test func midnightAndTonightKeepTheLoadedDays() throws {
    let entries = try daily(30)
    let window = TimelineWindow(now: date(15, 23), calendar: calendar)
    let loaded = window.loaded(from: entries).entries
    for now in [date(15, 23), date(16, 1), date(16, 7)] {
      #expect(window.filled(from: entries, calendar: calendar) == window)
      let days = TimelineDays.group(loaded, now: now, calendar: calendar)
      #expect(days.first?.isTonight == (now < date(16, 6)))
      #expect(days.flatMap(\.rows) == loaded)
      #expect(days.last?.window.lowerBound == window.start)
    }
  }

  @Test func entryMovedToAnUnloadedDayReturnsWithThatDay() throws {
    var entries = try daily(30)
    var window = TimelineWindow(now: date(15, 10), calendar: calendar)
    let moved = TimelineEntry(
      id: entries[3].id, value: .bottle(date: entries[20].value.date + 60, amount: nil))
    entries.remove(at: 3)
    entries.insert(moved, at: 19)
    #expect(!window.loaded(from: entries).entries.contains(moved))
    #expect(window.loaded(from: entries).entries.count == 13)
    var reached = window
    reached.reach(moved, calendar: calendar)
    #expect(reached.loaded(from: entries).entries.suffix(2).first == moved)
    window.add(try #require(window.loaded(from: entries).older), calendar: calendar)
    #expect(window.loaded(from: entries).entries.contains(moved))
  }

  @Test func daylightSavingUsesCalendarDayBounds() throws {
    let pacific = calendar.withTimeZone(try #require(TimeZone(identifier: "America/Los_Angeles")))
    for (month, day, hours) in [(3, 8, 23), (11, 1, 25)] {
      let noon = try #require(
        pacific.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12)))
      let days = TimelineDays.group([bottle(noon)], now: noon, calendar: pacific)
      let window = try #require(days.first?.window)
      #expect(window.upperBound.timeIntervalSince(window.lowerBound) == Double(hours * 3600))
      #expect(pacific.component(.hour, from: window.upperBound) == 0)
    }
  }

  @Test func ticksStayOnTheHourAfterAHalfHourClockChange() throws {
    let lordHowe = calendar.withTimeZone(try #require(TimeZone(identifier: "Australia/Lord_Howe")))
    let noon = try #require(
      lordHowe.date(from: DateComponents(year: 2026, month: 10, day: 4, hour: 12)))
    let day = try #require(TimelineDays.group([bottle(noon)], now: noon, calendar: lordHowe).first)
    let model = DayLineModel(window: day.window, entries: day.marks, runningIDs: [])
    let hours = model.clockHours(calendar: lordHowe)
    #expect(hours.map { lordHowe.component(.hour, from: $0) } == [1] + Array(3...23))
    #expect(hours.allSatisfy { lordHowe.component(.minute, from: $0) == 0 })
  }

  @Test(arguments: [300, 350, 360, 370, 420, 715, 725])
  func axisLabelsKeepNowClear(minute: Int) throws {
    let now = date(14, minute / 60, minute % 60)
    let noon = date(14, 12)
    let window = date(14, 0)..<date(15, 0)
    let labels = timelineLabels(in: window, now: now, folded: false)
    let present = try #require(labels.first)
    #expect(present.kind == .now)
    #expect(abs(present.maxX - present.minX - 24) < 0.001)
    let nearby = minute < 660 ? date(14, 6) : noon
    #expect(!labels.map(\.kind).contains(.hour(nearby)))
    #expect(labels.map(\.kind).contains(.hour(minute < 660 ? noon : date(14, 18))))
  }

  @Test(arguments: [350, 360, 370, 715, 720, 725])
  func foldedAxisLabelsShowNowInOnlyOneRow(minute: Int) {
    let now = date(14, minute / 60, minute % 60)
    let noon = date(14, 12)
    let morning = timelineLabels(in: date(14, 0)..<noon, now: now, folded: true)
    let afternoon = timelineLabels(in: noon..<date(15, 0), now: now, folded: true)
    #expect(morning.count(where: { $0.kind == .now }) == (now < noon ? 1 : 0))
    #expect(afternoon.count(where: { $0.kind == .now }) == (now < noon ? 0 : 1))
    #expect(afternoon.map(\.kind).contains(.hour(date(14, 18))))
    if minute >= 715 { #expect(morning.map(\.kind).contains(.hour(date(14, 6)))) }
  }

  @Test func axisLabelsClampEdgesAndPreferEarlierHours() {
    let model = DayLineModel(window: date(14, 0)..<date(15, 0), entries: [], runningIDs: [])
    let early = DayLineModel.AxisCandidate(date: date(14, 6), centerX: 0, width: 30)
    let later = DayLineModel.AxisCandidate(date: date(14, 9), centerX: 32, width: 30)
    let now = DayLineModel.AxisCandidate(date: date(14, 15), centerX: 100, width: 20)
    let labels = model.axisLabels(candidates: [later, early], now: now, width: 100, gap: 4)
    #expect(labels.map(\.kind) == [.now, .hour(early.date)])
    #expect(labels.map(\.centerX) == [90, 15])
  }

  private func timelineLabels(
    in window: Range<Date>, now: Date, folded: Bool
  ) -> [DayLineModel.AxisLabel] {
    let model = DayLineModel(window: window, entries: [], runningIDs: [])
    let inset: Double = folded ? 16 : 12
    let width: Double = 300
    func candidate(_ date: Date, width labelWidth: Double) -> DayLineModel.AxisCandidate {
      let center = inset + model.fraction(at: date) * (width - 2 * inset)
      return DayLineModel.AxisCandidate(date: date, centerX: center, width: labelWidth)
    }
    let hours = model.axisLabelHours(calendar: calendar, folded: folded)
    let labels = model.axisLabels(
      candidates: hours.map { candidate($0, width: folded ? 60 : 34) },
      now: candidate(now, width: folded ? 42 : 24), width: width, gap: 4)
    let visible = labels.sorted { $0.minX < $1.minX }
    for label in visible {
      #expect(label.minX >= 0 && label.maxX <= width)
    }
    for (left, right) in zip(visible, visible.dropFirst()) {
      #expect(right.minX - left.maxX >= 4)
    }
    return labels
  }

  @Test func clustersUsePreviousPositionAndNewestIDWithinEachLane() throws {
    let start = date(14, 0)
    let first = bottle(date(14, 2))
    let second = bottle(date(14, 3, 30))
    let newest = bottle(date(14, 5))
    let open = TimelineEntry(id: UUID(), value: .pumping(start: date(14, 5, 15)))
    let diaper = TimelineEntry(id: UUID(), value: .diaper(date: date(14, 3, 30), kind: .wet))
    let entries = [newest, diaper, open, first, second, bottle(date(15, 0))]
    let model = DayLineModel(window: start..<date(15, 0), entries: entries, runningIDs: [open.id])
    let marks = model.marks(width: 240, feedChip: 20, diaperChip: 18)
    let cluster = try #require(marks.first(where: { $0.count == 3 }))
    #expect(cluster.id == newest.id)
    #expect(cluster.position == 35)
    #expect(marks.count == 3)
    #expect(model.lastFeed == newest.value.date)
    #expect(DayLineModel.hit(marks, x: 35, lane: .feed, slop: 22)?.id == newest.id)
    #expect(DayLineModel.hit(marks, x: 57, lane: .diaper, slop: 22)?.id == diaper.id)
    #expect(DayLineModel.hit(marks, x: 58, lane: .diaper, slop: 22) == nil)
    #expect(DayLineModel.hit(marks, x: 53, lane: .feed, slop: 22)?.id == open.id)
  }

  @Test func estimateIsLimitedToCurrentWindow() {
    let model = DayLineModel(window: date(14, 0)..<date(15, 0), entries: [], runningIDs: [])
    let inside = date(14, 15)
    #expect(model.lastFeed == nil)
    #expect(model.estimate(.around(inside), isCurrent: true) == inside)
    #expect(model.estimate(.around(inside), isCurrent: false) == nil)
    #expect(model.estimate(.around(date(15, 0)), isCurrent: true) == nil)
    #expect(model.estimate(.running, isCurrent: true) == nil)
    #expect(model.estimate(.off, isCurrent: true) == nil)
    let upcoming = model.estimateMarker(.around(inside), isCurrent: true, now: inside - 1)
    #expect(upcoming == .time(inside))
    #expect(model.estimateMarker(.around(inside), isCurrent: true, now: inside) == .now)
    #expect(model.estimateMarker(.around(inside), isCurrent: false, now: inside) == nil)
    let yesterday = NextFeedEstimate.around(date(13, 23))
    #expect(model.estimateMarker(yesterday, isCurrent: true, now: date(14, 1)) == .now)
  }
}

extension Calendar {
  fileprivate func withTimeZone(_ zone: TimeZone) -> Self {
    var copy = self
    copy.timeZone = zone
    return copy
  }
}
