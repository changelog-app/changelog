import Foundation
import Testing

@testable import Core

struct DayLineWindowTests {
  private let now = Date(timeIntervalSinceReferenceDate: 0)

  @Test func windowProjectsBothEdgesAndNow() {
    let window = DayLineWindow(now: now)
    #expect(window.fraction(for: now - 43_200) == 0)
    #expect(window.fraction(for: now) == 6.0 / 7)
    #expect(window.fraction(for: now + 7200) == 1)
    #expect(window.fraction(for: now - 86_400) == 0)
  }

  @Test func clusterChainsAdjacentMarksButSplitsAtExactThreshold() throws {
    let window = DayLineWindow(now: now)
    let marks = [0, 8, 16, 25].map {
      WidgetSnapshot.Mark(date: window.start + Double($0) * 60, kind: .bottle, side: nil)
    }
    let clusters = window.clusters(marks, width: 840, chip: 10)
    #expect(clusters.map(\.count) == [3, 1])
    let first = try #require(clusters.first)
    #expect(first.mark == marks[2])
    #expect(abs(first.fraction * 840 - 8) < 0.000_001)
  }

  @Test func estimateRemainsVisibleAfterItsTimeButNotWhileNursing() throws {
    let bottle = CareEvent(date: now, kind: .bottle(amount: nil))
    let snapshot = WidgetSnapshot(
      summary: Summary(events: [bottle]), generatedAt: now, intervalMinutes: 180)
    let estimate = try #require(snapshot.nextFeedAround)
    #expect(snapshot.visibleEstimate(now: now) == nil)
    #expect(snapshot.visibleEstimate(now: estimate - 7200) == estimate)
    #expect(snapshot.visibleEstimate(now: estimate + 43_200) == estimate)
    #expect(snapshot.visibleEstimate(now: estimate + 43_201) == nil)
    let data = Data(#"{"generatedAt":0,"nextFeedAround":30,"runningFeedStart":-60}"#.utf8)
    let running = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
    #expect(running.visibleEstimate(now: now) == nil)
  }

  @Test func heroUsesWholeMinutesAndDoesNotWrapAtMidnight() {
    #expect(DayLineWindow.hero(since: now - 59, now: now, running: false) == "just now")
    #expect(DayLineWindow.hero(since: now - 59, now: now, running: true) == "0m")
    #expect(DayLineWindow.hero(since: now - 2759, now: now, running: true) == "45m")
    #expect(DayLineWindow.hero(since: now - 7500, now: now, running: false) == "2h 05m")
    #expect(DayLineWindow.hero(since: now - 93_900, now: now, running: false) == "26h 05m")
  }
}
