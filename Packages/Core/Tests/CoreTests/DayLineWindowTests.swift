import Foundation
import Testing

@testable import Core

struct DayLineWindowTests {
  @Test func plotLabelsStayInsideAndLeaveFourPoints() throws {
    let labels = DayLineWindow.plotLabels(
      nowCenter: 97, nowWidth: 24, hours: [(0, 18), (22, 18), (45, 26), (80, 16)], plotWidth: 100)
    #expect(labels.now == 76...100)
    #expect(labels.hours == [0: 0...18, 2: 32...58])
    let now = try #require(labels.now)
    let last = try #require(labels.hours[2])
    #expect(now.lowerBound - last.upperBound >= 4)
  }
  private let now = Date(timeIntervalSinceReferenceDate: 0)

  @Test func windowProjectsBothEdgesAndNow() {
    let window = DayLineWindow(now: now)
    #expect(window.fraction(for: now - 43_200) == 0)
    #expect(window.fraction(for: now) == 6.0 / 7)
    #expect(window.fraction(for: now + 7200) == 1)
    #expect(window.fraction(for: now - 86_400) == 0)
  }

  @Test func laneSplitPreservesInputOrder() {
    let kinds: [WidgetSnapshot.Mark.Kind] = [.diaper, .nursing, .diaper, .bottle]
    let marks = kinds.enumerated().map { index, kind in
      WidgetSnapshot.Mark(date: now - Double(index) * 60, kind: kind, side: nil)
    }
    let lanes = DayLineWindow.lanes(marks)
    #expect(lanes.feeds == [marks[1], marks[3]])
    #expect(lanes.diapers == [marks[0], marks[2]])
  }

  @Test func estimateRequiresAnIdleWindow() {
    let window = DayLineWindow(now: now)
    #expect(window.showsEstimate(window.start, running: nil))
    #expect(window.showsEstimate(window.end, running: nil))
    #expect(!window.showsEstimate(window.start - 1, running: nil))
    #expect(!window.showsEstimate(window.end + 1, running: nil))
    #expect(!window.showsEstimate(window.end, running: now - 60))
  }

  @Test func quickLogFiltersHistoryAndEstimateBeforeProjection() {
    let window = DayLineWindow(now: now, quickLog: true)
    #expect(window.fraction(for: now) == 6.0 / 7)
    let snapshot = WidgetSnapshot(
      summary: Summary(events: [
        CareEvent(date: now - 10_801, kind: .diaper(.wet)),
        CareEvent(date: now - 10_800, kind: .bottle(amount: nil)),
      ]), generatedAt: now, intervalMinutes: 210)
    #expect(snapshot.visibleMarks(now: now).count == 2)
    #expect(snapshot.visibleMarks(now: now, quickLog: true).map(\.date) == [window.start])
    #expect(snapshot.visibleMarks(now: now + 1, quickLog: true).isEmpty)
    #expect(snapshot.visibleEstimate(now: now, quickLog: true) == now + 1800)
    #expect(snapshot.visibleEstimate(now: now - 1, quickLog: true) == nil)
  }

  @Test(arguments: [(5, 50), (6, 0), (6, 10), (11, 55), (12, 5), (10, 10)])
  func nearbyHoursYieldToNow(hour: Int, minute: Int) {
    let current = now + Double((hour * 60 + minute) * 60)
    let window = DayLineWindow(now: current)
    let plot = 270.0
    let center = plot * window.fraction(for: current)
    let nearest = now + Double((hour + 1) / 3 * 3 * 3600)
    for width in [30.0, 44.0] {
      let left = DayLineWindow.hourLabelLeft(
        center: plot * window.fraction(for: nearest), width: width, plotWidth: plot,
        nowFrame: (center - 12)...(center + 12), previousEdge: -.infinity)
      #expect(left == nil)
    }
  }

  @Test func hourLabelsKeepFourPointsOfClearance() {
    func left(_ center: Double) -> Double? {
      DayLineWindow.hourLabelLeft(
        center: center, width: 30, plotWidth: 270, nowFrame: 218...242, previousEdge: 50)
    }
    #expect(left(68) == nil)
    #expect(left(69) == 54)
    #expect(left(199) == 184)
    #expect(left(200) == nil)
    #expect(left(260) == nil)
  }

  private func line(_ minutes: [Double], in window: DayLineWindow) -> [WidgetSnapshot.Mark] {
    minutes.map { .init(date: window.start + $0 * 60, kind: .bottle, side: nil) }
  }

  @Test func clusterJoinsTheClosestMarksButSplitsAtExactThreshold() {
    let window = DayLineWindow(now: now)
    let marks = line([0, 7, 16, 25], in: window)
    let clusters = window.clusters(marks, width: 840, chip: 10)
    #expect(clusters.map(\.count) == [2, 1, 1])
    #expect(clusters.map(\.mark) == Array(marks.dropFirst()))
    #expect(zip(clusters, [3.5, 16, 25]).allSatisfy { abs($0.fraction * 840 - $1) < 0.000_001 })
  }

  /// Large's chips once turned a feed every 48 minutes into a single chip on an empty line.
  @Test func evenlySpacedMarksStaySpreadOut() {
    let window = DayLineWindow(now: now)
    let marks = line((0..<15).map { 10 + Double($0) * 48 }, in: window)
    let clusters = window.clusters(marks, width: 294, chip: 22)
    #expect(clusters.map(\.count) == [1] + Array(repeating: 2, count: 7))
    #expect(
      zip(clusters, clusters.dropFirst()).allSatisfy {
        ($1.fraction - $0.fraction) * 294 >= 0.9 * 22
      })
    // The oldest mark ages out. The other chips stay where they were.
    let later = window.clusters(Array(marks.dropFirst()), width: 294, chip: 22)
    #expect(later == Array(clusters.dropFirst()))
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

  @Test(arguments: [
    (59, false, ["just now"]),
    (59, true, ["0m"]),
    (2700, false, ["45m"]),
    (3600, false, ["1h 00m", "1h"]),
    (46799, false, ["12h 59m", "12h"]),
  ])
  func heroFormsKeepMinutesOrFloorToWholeHours(seconds: Int, running: Bool, forms: [String]) {
    let result = DayLineWindow.heroForms(since: now - Double(seconds), now: now, running: running)
    #expect(result == forms)
  }
}
