import Core
import Foundation
import Synchronization
import Testing
import WidgetKit

struct WidgetProviderTests {
  private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)

  @Test func quickLogOverridesEveryActionOutsideAvailableRealContent() throws {
    let practice = WidgetSnapshot(
      practiceRunningFeedStart: now, lastFeedStart: now, lastDiaper: nil, generatedAt: now)
    for content: CareWidgetContent in [
      .emptyDemo, .ready(practice), .practiceUnavailable, .unavailable,
    ] {
      let _: OpenQuickLogAppIntent = try #require(content.quickLogOverride)
    }
    #expect(CareWidgetContent.empty.quickLogOverride == nil)
    let real = WidgetSnapshot(summary: Summary(events: []), generatedAt: now)
    #expect(CareWidgetContent.ready(real).quickLogOverride == nil)
  }

  @MainActor
  @Test func practiceMarkerMatchesAcrossStates() {
    let snapshot = WidgetSnapshot(
      practiceRunningFeedStart: nil, lastFeedStart: now, lastDiaper: nil, generatedAt: now)
    for content: CareWidgetContent in [.emptyDemo, .practiceUnavailable, .ready(snapshot)] {
      #expect(content.practice)
    }
    #expect(!CareWidgetContent.empty.practice)
    #expect(!CareWidgetContent.unavailable.practice)
  }

  @Test(arguments: [true, false])
  func requestRechecksEnrollmentAndPendingWritesAfterNetworkWait(switchLog: Bool) async throws {
    let member = CareWidgetFile.Member(user: UUID(), log: UUID(), join: UUID())
    let selected = Mutex(CareWidgetFile.Selection(mode: .membershipPractice, member: member))
    let fetched = Mutex(false)
    let endpoint = try #require(URL(string: "https://example.invalid/functions/v1/widget-summary"))
    let access = WidgetCredentials.Access(
      device: UUID(), user: member.user, log: member.log, join: member.join, endpoint: endpoint,
      key: Data(repeating: 0, count: 32))
    let pending = WidgetSnapshot(
      practiceRunningFeedStart: nil, lastFeedStart: now, lastDiaper: nil, generatedAt: now)
    let sources = CareWidgetProvider.Sources(
      selection: { selected.withLock { $0 } }, access: { access },
      fallback: { scope in
        #expect(scope == member && fetched.withLock { $0 })
        return .init(member: member, snapshot: pending, hasPendingUploads: true)
      },
      fetch: { url, key in
        #expect(url == endpoint && key == access.key)
        fetched.withLock { $0 = true }
        if switchLog {
          selected.withLock { $0.member = .init(user: member.user, log: UUID(), join: UUID()) }
        }
        let json =
          #"{"last_feed_at_ms":1,"last_diaper_at_ms":2,"nursing_since_ms":null,"updated_at_ms":3}"#
        return try JSONDecoder().decode(PracticeWidgetTimes.self, from: Data(json.utf8))
      })
    let result = await CareWidgetProvider(sources: sources) {
      Issue.record("Membership request opened the real snapshot")
      return nil
    }.refreshedEntry(isPreview: false)
    switch result.content {
    case .ready(let snapshot): #expect(!switchLog && snapshot == pending)
    case .unavailable: #expect(switchLog)
    default: Issue.record("Unexpected practice timeline state")
    }
  }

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

  @Test func pumpAloneKeepsStopAndMinuteUpdates() {
    let snapshot = WidgetSnapshot(
      summary: Summary(events: [CareEvent(date: now, kind: .pumpStart)]), generatedAt: now)
    let entry = CareWidgetProvider { snapshot }.entry(isPreview: false, now: now)
    #expect(entry.content.snapshot?.runningPumpStart == now)
    #expect(entry.timeline.entries.count == 181)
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

  @MainActor
  @Test func nextFeedEstimateSurvivesTimelineBeforeAndAfterItsTime() throws {
    let feed = CareEvent(date: now - 10 * 60, kind: .bottle(amount: nil))
    let snapshot = WidgetSnapshot(
      summary: Summary(events: [feed]), generatedAt: now, intervalMinutes: 180)
    let provider = CareWidgetProvider { snapshot }
    let entry = provider.entry(isPreview: false, now: now)
    let estimate = now + 170 * 60
    let later = try #require(entry.timeline.entries.first { $0.date > estimate })
    for item in [entry, later] {
      let face = NextFeedAccessoryFace(
        content: item.content, now: item.date, family: .accessoryCircular)
      #expect(face.state == .around(estimate))
      let time = estimate.formatted(.dateTime.hour().minute())
      #expect(face.accessibilitySummary == "Next feed estimate: around \(time).")
    }
  }

  @Test(arguments: [
    (0.0, "just now", "0min"), (59.0, "just now", "0min"), (60.0, "1min ago", "1min"),
    (8101.0, "2h 15min ago", "2h 15min"), (93_600.0, "26h ago", "26h"),
    (93_900.0, "26h 5min ago", "26h 5min"), (-120.0, "in 2min", "0min"),
  ])
  func minuteCopy(seconds: Double, age: String, elapsed: String) {
    let date = now.addingTimeInterval(-seconds)
    #expect(MinuteText.ago(date, now: now) == age)
    #expect(MinuteText.elapsed(date, now: now) == elapsed)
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
