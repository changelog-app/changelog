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

  @Test func emptyCurrentDayAppearsOnlyWithHistory() throws {
    #expect(TimelineDays.group([], now: date(15, 10), calendar: calendar).isEmpty)
    let days = TimelineDays.group([bottle(date(14, 10))], now: date(15, 10), calendar: calendar)
    let current = try #require(days.first)
    #expect(current.isCurrent)
    #expect(current.rows.isEmpty)
    #expect(current.marks.isEmpty)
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

  @Test(arguments: [5 * 60, 5 * 60 + 50, 6 * 60, 6 * 60 + 10, 11 * 60 + 55, 12 * 60 + 5])
  func axisLabelFramesKeepNowClear(minute: Int) throws {
    let now = date(14, minute / 60, minute % 60)
    let noon = date(14, 12)
    let midnight = date(14, 0)
    let end = date(15, 0)
    let folded = now < noon ? midnight..<noon : noon..<end
    let widget = now.addingTimeInterval(-12 * 3600)..<now.addingTimeInterval(2 * 3600)
    let layouts: [(Range<Date>, Double, Double, Int, Double, Double)] = [
      (midnight..<end, 320, 12, 6, 24, 34),
      (folded, 270, 16, 6, 42, 60),
      (widget, 130, 10, 3, 20, 30),
    ]
    for (window, width, inset, cadence, nowWidth, hourWidth) in layouts {
      let model = DayLineModel(window: window, entries: [], runningIDs: [])
      let hours = model.clockHours(calendar: calendar).filter {
        calendar.component(.hour, from: $0).isMultiple(of: cadence)
      }
      func x(_ date: Date) -> Double {
        inset + model.fraction(at: date) * (width - 2 * inset)
      }
      let frames = DayLineModel.axisLabelFrames(
        [(x(now), nowWidth)] + hours.map { (x($0), hourWidth) }, width: width)
      let present = try #require(frames[0])
      #expect(abs(present.upperBound - present.lowerBound - nowWidth) < 0.001)
      if window == midnight..<end {
        let nearby = try #require(hours.firstIndex(of: minute < 11 * 60 ? date(14, 6) : noon))
        #expect(frames[nearby + 1] == nil)
        #expect(frames[hours.count] != nil)
      }
      let visible = frames.compactMap { $0 }.sorted { $0.lowerBound < $1.lowerBound }
      for frame in visible {
        #expect(frame.lowerBound >= 0 && frame.upperBound <= width)
      }
      for (left, right) in zip(visible, visible.dropFirst()) {
        #expect(right.lowerBound - left.upperBound >= 4)
      }
    }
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
  }
}

extension Calendar {
  fileprivate func withTimeZone(_ zone: TimeZone) -> Self {
    var copy = self
    copy.timeZone = zone
    return copy
  }
}
