import Foundation
import Testing

@testable import Core

struct LogTimeSelectionTests {
  private let now = Date(timeIntervalSinceReferenceDate: 120_000)

  @Test func wheelKeepsTheSelectedTimeWhileStepperFollowsSaveTime() {
    let picked = now.addingTimeInterval(-17 * 60)
    let wheel = LogTimeSelection.now.choosingClockTime(picked, at: now) { _, _ in nil as String? }
    let saved = now.addingTimeInterval(5 * 60)
    #expect(wheel.selection.date(at: saved) == picked)
    #expect(wheel.selection.offset(at: saved).minutes == 22)
    #expect(LogTimeSelection.offset(LogTimeOffset(minutes: 17)).date(at: saved) != picked)
  }

  @Test func wheelClampsToTheLastTwentyFourHours() {
    let oldest = now.addingTimeInterval(-86_400)
    let ancient = LogTimeSelection.now.choosingClockTime(.distantPast, at: now) { _, _ in
      nil as String?
    }
    let future = LogTimeSelection.now.choosingClockTime(.distantFuture, at: now) { _, _ in
      nil as String?
    }
    #expect(ancient.selection.date(at: now) == oldest)
    #expect(future.selection.date(at: now) == now)
  }

  @Test func wheelPickInsideSessionStopsAtItsEnd() {
    let end = now.addingTimeInterval(-10 * 60)
    let prior = CareEvent(date: end, kind: .pump(amount: nil, duration: 300))
    let timeline = Timeline(events: [prior], now: now)
    let inside = end.addingTimeInterval(-60)
    let result = LogTimeSelection.now.choosingClockTime(inside, at: now) { date, through in
      CorrectionValidator.logSessionIssue(
        .pumping(start: date), through: through, timeline: timeline, now: now)
    }
    #expect(result.selection == .clock(end))
    #expect(result.limit?.error == .overlapsPump)
    #expect(result.limit?.conflictingEnd == end)
  }

  @Test func laterPickCannotPutAnInstantPumpInsideAnotherSession() {
    let end = now.addingTimeInterval(-600)
    let prior = CareEvent(date: end, kind: .pump(amount: nil, duration: 300))
    let timeline = Timeline(events: [prior], now: now)
    let current = LogTimeSelection.offset(LogTimeOffset(minutes: 17))
    let result = current.choosingClockTime(end.addingTimeInterval(-120), at: now) { date, through in
      CorrectionValidator.logSessionIssue(
        .pump(end: date, amount: nil, duration: nil), through: through, timeline: timeline, now: now
      )
    }
    #expect(result.selection == current)
    #expect(result.limit?.error == .overlapsPump)
  }

  @Test(arguments: [-3600.0, -60])
  func aTimeThatDoesNotFitLocksNoPick(pick: TimeInterval) {
    let prior = CareEvent(
      date: now.addingTimeInterval(-300), kind: .pump(amount: nil, duration: 1200))
    let timeline = Timeline(events: [prior], now: now)
    let inside = LogTimeSelection.offset(LogTimeOffset(minutes: 15))
    let choice = now.addingTimeInterval(pick)
    let result = inside.choosingClockTime(choice, at: now) { date, through in
      CorrectionValidator.logSessionIssue(
        .pump(end: date, amount: nil, duration: nil), through: through, timeline: timeline, now: now
      )
    }
    #expect(result.selection == .clock(choice))
    #expect(result.limit == nil)
  }
}
