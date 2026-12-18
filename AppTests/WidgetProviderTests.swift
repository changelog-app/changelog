import Core
import Foundation
import Testing

struct WidgetProviderTests {
  private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)

  @Test func previewUsesSyntheticTimesWithoutReadingFile() {
    let provider = CareWidgetProvider {
      Issue.record("Gallery preview must not read the App Group")
      return nil
    }
    let entry = provider.entry(isPreview: true, now: now)
    guard case .ready(let sample) = entry.content else {
      Issue.record("Expected gallery sample")
      return
    }
    #expect(sample.runningFeedStart == now.addingTimeInterval(-8 * 60))
    #expect(sample.lastDiaper == now.addingTimeInterval(-45 * 60))
  }

  @Test func unreadableFileRetriesAfterFifteenMinutes() {
    let provider = CareWidgetProvider { throw CocoaError(.fileReadNoPermission) }
    let entry = provider.entry(isPreview: false, now: now)
    guard case .unavailable = entry.content else {
      Issue.record("Expected unavailable, not empty")
      return
    }
    #expect(entry.retryDate == now.addingTimeInterval(15 * 60))
  }

  @Test func populatedTimelineCoversThreeHoursOnMinuteBoundaries() {
    let entry = CareWidgetProvider().entry(isPreview: true, now: now)
    let dates = entry.timeline.entries.map(\.date)
    #expect(dates.first == now)
    #expect(dates.count == 181)
    #expect(dates[1] > now && dates[1].timeIntervalSince(now) <= 60)
    for (index, date) in dates.enumerated().dropFirst() {
      #expect(date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60) == 0)
      if index > 1 { #expect(date.timeIntervalSince(dates[index - 1]) == 60) }
    }
  }

  @Test(arguments: [
    (0.0, "just now"), (59, "just now"), (60, "1 min ago"), (8101, "2 h 15 min ago"),
    (93_600, "26 h ago"), (93_900, "26 h 5 min ago"), (-120, "in 2 min"),
  ])
  func minuteCopy(seconds: Double, expected: String) {
    #expect(MinuteText.ago(now.addingTimeInterval(-seconds), now: now) == expected)
    #expect(
      MinuteText.elapsed(now.addingTimeInterval(-seconds), now: now)
        == "\(Int(max(0, seconds) / 60)) min")
  }

  @Test func emptyPracticeSnapshotKeepsPracticeLabel() {
    let practice = WidgetSnapshot(summary: Summary(events: []), generatedAt: now, practice: true)
    let entry = CareWidgetProvider { practice }.entry(isPreview: false, now: now)
    guard case .ready(let snapshot) = entry.content else {
      Issue.record("Expected a labeled practice snapshot")
      return
    }
    #expect(snapshot.practice == true)
    #expect(snapshot.lastFeedStart == nil)
  }

  @Test(arguments: [true, false]) func missingOrEmptyFileWaitsForSave(missing: Bool) {
    let empty = WidgetSnapshot(summary: Summary(events: []), generatedAt: now)
    let entry = CareWidgetProvider { missing ? nil : empty }.entry(isPreview: false, now: now)
    guard case .empty = entry.content else {
      Issue.record("Expected empty, not unavailable")
      return
    }
    #expect(entry.retryDate == nil)
  }
}
