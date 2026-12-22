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

  enum RefreshRace: CaseIterable {
    case switchLog, signedOut, removed, pending, synced, unreadable, revoked, unchanged
  }

  @Test(arguments: RefreshRace.allCases)
  func requestRechecksEnrollmentAndLocalWritesAfterNetworkWait(race: RefreshRace) async throws {
    let member = CareWidgetFile.Member(user: UUID(), log: UUID(), join: UUID())
    let selected = Mutex<CareWidgetFile.Selection?>(
      .init(mode: .membershipPractice, member: member))
    let endpoint = try #require(URL(string: "https://example.invalid/functions/v1/widget-summary"))
    let access = WidgetCredentials.Access(
      device: UUID(), user: member.user, log: member.log, join: member.join, endpoint: endpoint,
      key: Data(repeating: 0, count: 32))
    let previous = WidgetSnapshot(
      practiceRunningFeedStart: nil, lastFeedStart: nil, lastDiaper: now - 60,
      generatedAt: now - 60)
    let saved = WidgetSnapshot(
      practiceRunningFeedStart: nil, lastFeedStart: now, lastDiaper: nil, generatedAt: now)
    let local = Mutex<CareWidgetFile.Fallback?>(
      .init(member: member, snapshot: previous, hasPendingUploads: false))
    let fetched = Mutex(false)
    let sources = CareWidgetProvider.Sources(
      selection: { selected.withLock { $0 } },
      access: { race == .revoked && fetched.withLock { $0 } ? nil : access },
      fallback: { scope in
        #expect(scope == member)
        if (race == .unreadable || race == .revoked) && fetched.withLock({ $0 }) {
          throw CocoaError(.fileReadNoPermission)
        }
        return local.withLock { $0 }
      },
      fetch: { url, key in
        #expect(url == endpoint && key == access.key)
        fetched.withLock { $0 = true }
        switch race {
        case .switchLog:
          selected.withLock { $0?.member = .init(user: member.user, log: UUID(), join: UUID()) }
        case .signedOut:
          selected.withLock { $0 = nil }
        case .removed:
          local.withLock { $0 = nil }
        case .pending, .synced:
          local.withLock {
            $0 = .init(member: member, snapshot: saved, hasPendingUploads: race == .pending)
          }
        case .unreadable, .revoked, .unchanged: break
        }
        let json =
          #"{"last_feed_at_ms":null,"last_diaper_at_ms":null,"nursing_since_ms":null,"updated_at_ms":3}"#
        return try JSONDecoder().decode(PracticeWidgetTimes.self, from: Data(json.utf8))
      })
    let result = await CareWidgetProvider(sources: sources) {
      Issue.record("Membership request opened the real snapshot")
      return nil
    }.refreshedEntry(isPreview: false)
    checkRefresh(result, race: race, previous: previous, saved: saved)
  }

  private func checkRefresh(
    _ result: CareWidgetEntry, race: RefreshRace, previous: WidgetSnapshot, saved: WidgetSnapshot
  ) {
    switch race {
    case .pending, .synced:
      #expect(result.content.snapshot == saved)
    case .unreadable:
      #expect(result.content.snapshot == previous)
    case .unchanged:
      #expect(result.isEmptyPractice)
    case .removed, .revoked:
      guard case .practiceUnavailable = result.content else {
        Issue.record("Cleared fallback must not be restored")
        return
      }
    case .switchLog, .signedOut:
      guard case .unavailable = result.content else {
        Issue.record("Changed enrollment must not display the previous enrollment's times")
        return
      }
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
