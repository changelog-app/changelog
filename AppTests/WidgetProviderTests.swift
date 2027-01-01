import Foundation
import Synchronization
import Testing
import WidgetKit

@testable import Core

struct WidgetProviderTests {
  private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)

  @Test func quickLogOverridesEveryActionOutsideAvailableRealContent() throws {
    let practice = WidgetSnapshot(
      practiceRunningFeedStart: now, lastFeedStart: now, lastDiaper: nil, generatedAt: now)
    for content: CareWidgetContent in [
      .emptyDemo, .demoMode, .ready(practice), .unavailable,
    ] {
      let _: OpenQuickLogAppIntent = try #require(content.quickLogOverride)
    }
    #expect(CareWidgetContent.empty.quickLogOverride == nil)
    let real = WidgetSnapshot(summary: Summary(events: []), generatedAt: now)
    #expect(CareWidgetContent.ready(real).quickLogOverride == nil)
  }

  @Test func projectedDemoNeverReadsLegacySelection() async {
    let sessionID = UUID()
    let sources = CareWidgetProvider.Sources(
      projection: { .demo(sessionID: sessionID) },
      selection: {
        Issue.record("Demo read the previous widget selection")
        return nil
      })
    let entry = await CareWidgetProvider(sources: sources).refreshedEntry(isPreview: false)
    #expect(entry.content.isDemoSession)
    #expect(entry.content.modeLabel == "Demo")
    #expect(entry.content.snapshot == nil)
  }

  @Test(arguments: [
    DemoModeProjection.demo(sessionID: UUID()), .real(generation: UUID()), .unavailable,
  ])
  func modeChangingWhileSnapshotLoadsDiscardsPreviousTimes(latest: DemoModeProjection) async {
    let projection = Mutex(DemoModeProjection.real(generation: UUID()))
    let sources = CareWidgetProvider.Sources(
      projection: { projection.withLock { $0 } }, selection: { .init(mode: .real) })
    let snapshot = WidgetSnapshot(
      summary: Summary(events: [CareEvent(date: now, kind: .diaper(.wet))]), generatedAt: now)
    let provider = CareWidgetProvider(sources: sources) {
      projection.withLock { $0 = latest }
      return snapshot
    }
    let entry = await provider.refreshedEntry(isPreview: false)
    #expect(entry.content.snapshot == nil)
    if case .demo = latest {
      #expect(entry.content.isDemoSession)
    } else {
      #expect(entry.content.unavailable)
    }
  }
}

#if DEBUG
  extension WidgetProviderTests {
    @Test(arguments: [true, false])
    func realMemberUsesNewerContentOnlyWithRealKey(realKey: Bool) async throws {
      let member = CareWidgetFile.Member(user: UUID(), log: UUID(), join: UUID())
      var key = try widgetAccess(member)
      key.real = realKey
      let own = [CareEvent(date: now, kind: .diaper(.dirty))]
      let local = WidgetSnapshot(summary: Core.Summary(events: own), generatedAt: now)
      let (upload, answer) = (UUID(), answer(now + 60))
      let generation = UUID()
      let sources = CareWidgetProvider.Sources(
        projection: { .real(generation: generation) },
        selection: { .init(mode: .real, member: member) },
        access: { [key] in key },
        known: { .init(member: $0, upload: upload, shared: own.revision) },
        phone: { [phone = record(own)] in phone },
        fetch: { _ in
          #expect(realKey)
          return answer
        })
      let entry = await CareWidgetProvider(sources: sources, read: { local })
        .refreshedEntry(isPreview: false)
      let snapshot = try #require(entry.content.snapshot)
      #expect(snapshot.practice == false)
      #expect(snapshot.lastDiaper == (realKey ? now + 60 : now))
      #expect(snapshot.lastDiaperKind == (realKey ? .wet : .dirty))

      // Caught up since: this phone's own snapshot stands, totals included.
      var caughtUp = sources
      caughtUp.known = { asked in
        #expect(asked == member)
        return .init(member: asked, upload: answer.upload, shared: nil)
      }
      let caught = await CareWidgetProvider(sources: caughtUp, read: { local })
        .refreshedEntry(isPreview: false)
      #expect(caught.content.snapshot == local)
    }
  }
#endif

extension WidgetProviderTests {
  @MainActor
  @Test func practiceMarkerMatchesAcrossStates() {
    let snapshot = WidgetSnapshot(
      practiceRunningFeedStart: nil, lastFeedStart: now, lastDiaper: nil, generatedAt: now)
    for content: CareWidgetContent in [.emptyDemo, .ready(snapshot)] {
      #expect(content.practice)
    }
    #expect(!CareWidgetContent.empty.practice)
    #expect(!CareWidgetContent.unavailable.practice)
  }

  enum RefreshRace: CaseIterable {
    case switchLog, signedOut, revoked, saved, failedFetch, unchanged
  }

  @Test(arguments: RefreshRace.allCases)
  func requestRechecksEnrollmentAndLocalWritesAfterNetworkWait(race: RefreshRace) async throws {
    let member = CareWidgetFile.Member(user: UUID(), log: UUID(), join: UUID())
    let selected = Mutex<CareWidgetFile.Selection?>(.init(mode: .real, member: member))
    var key = try widgetAccess(member)
    key.real = true
    let own = [CareEvent(date: now - 60, kind: .diaper(.wet))]
    let previous = WidgetSnapshot(summary: Summary(events: own), generatedAt: now - 60)
    let saved = WidgetSnapshot(
      summary: Summary(events: [CareEvent(date: now, kind: .diaper(.wet))]), generatedAt: now)
    let local = Mutex(previous)
    let fetched = Mutex(false)
    let sources = CareWidgetProvider.Sources(
      projection: { .real(generation: member.log) },
      selection: { selected.withLock { $0 } },
      access: { [key] in race == .revoked && fetched.withLock { $0 } ? nil : key },
      known: { .init(member: $0, upload: UUID(), shared: own.revision) },
      phone: { [phone = record(own)] in phone },
      fetch: { [answer = answer(now + 60), key] sent in
        #expect(sent == key)
        fetched.withLock { $0 = true }
        switch race {
        case .switchLog:
          selected.withLock { $0?.member = .init(user: member.user, log: UUID(), join: UUID()) }
        case .signedOut: selected.withLock { $0 = nil }
        case .saved: local.withLock { $0 = saved }
        case .revoked, .failedFetch, .unchanged: break
        }
        if race == .failedFetch { throw URLError(.timedOut) }
        return answer
      })
    let entry = await CareWidgetProvider(sources: sources, read: { local.withLock { $0 } })
      .refreshedEntry(isPreview: false)
    #expect(fetched.withLock { $0 })
    switch race {
    case .switchLog, .signedOut:
      // Changed enrollment must not display the previous enrollment's times.
      #expect(entry.content.unavailable)
    case .revoked, .failedFetch: #expect(entry.content.snapshot == previous)
    case .saved: #expect(entry.content.snapshot == saved)
    case .unchanged: #expect(entry.content.snapshot?.lastDiaper == now + 60)
    }
  }

  private func widgetAccess(_ member: CareWidgetFile.Member) throws -> WidgetCredentials.Access {
    let endpoint = try #require(URL(string: "https://example.invalid/functions/v1/widget-summary"))
    return WidgetCredentials.Access(
      device: UUID(), user: member.user, log: member.log, join: member.join, endpoint: endpoint,
      key: Data(repeating: 0, count: 32))
  }

  /// Another phone's diaper, and what was in the log here.
  private func answer(_ wet: Date, upload: UUID = UUID()) -> LogWidgetAnswer {
    LogWidgetAnswer(
      upload: upload, uploadedAt: wet,
      content: WidgetContent(
        events: [CareEvent(date: wet, kind: .diaper(.wet))], now: wet, calendar: .current))
  }

  private func record(_ events: [CareEvent]) -> PhoneWidgetState {
    PhoneWidgetState(
      summary: Core.Summary(events: events), revision: events.revision, estimate: .off,
      volumeUnit: .milliliters)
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

  @Test func timelineKeepsEveryMinuteUntilItsRefreshThenTenMinuteSteps() {
    let entry = CareWidgetProvider().entry(isPreview: true, now: now)
    let timeline = entry.timeline
    let dates = timeline.entries.map(\.date)
    #expect(timeline.policy == .after(now + 60 * 60))
    let minute = now - now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
    #expect(dates.first == now)
    #expect(Array(dates[1...60]) == (1...60).map { minute + Double($0) * 60 })
    let late = dates.dropFirst(61)
    #expect(
      late.allSatisfy {
        $0.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 600) == 0
      })
    #expect(zip(late, late.dropFirst()).allSatisfy { $1.timeIntervalSince($0) == 600 })
    #expect(late.first.map { $0 > dates[60] && $0 <= dates[60] + 600 } == true)
    #expect(late.last.map { $0 > minute + 170 * 60 && $0 <= minute + 180 * 60 } == true)
  }

  /// iOS rejects an update past 10 MB. A Large drawing of the busiest day measured 27 KB; 30 KB leaves
  /// room for wider iPhones. Clear and Tinted store four per entry: two looks, light and dark.
  @Test func aBusyDayFitsOnAClearHomeScreen() {
    let entries = CareWidgetProvider().entry(isPreview: true, now: now).timeline.entries.count
    #expect(entries * 4 * 30_000 < 10_485_760 * 9 / 10)
  }

  @MainActor
  @Test func nextFeedEstimateSurvivesTimelineBeforeAndAfterItsTime() throws {
    let now = self.now - self.now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
    let feed = CareEvent(date: now - 130 * 60, kind: .bottle(amount: nil))
    let snapshot = WidgetSnapshot(
      summary: Summary(events: [feed]), generatedAt: now, intervalMinutes: 180)
    let provider = CareWidgetProvider { snapshot }
    let entry = provider.entry(isPreview: false, now: now)
    let estimate = now + 50 * 60
    for minute in [estimate - 60, estimate, estimate + 60] {
      let item = try #require(entry.timeline.entries.first { $0.date == minute })
      let face = NextFeedAccessoryFace(content: item.content, now: item.date)
      let time = estimate.formatted(.dateTime.hour().minute())
      #expect(face.rows.last?.glyph == .estimate)
      guard minute < estimate else {
        #expect(face.rows.last?.value == .words("around now"))
        #expect(face.rows.last?.speech == "Estimated feed around now")
        continue
      }
      guard case .clock? = face.rows.last?.value else {
        Issue.record("Missing estimate clock")
        continue
      }
      #expect(face.rows.last?.speech == "Estimated feed at \(time)")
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
