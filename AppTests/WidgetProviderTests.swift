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
      .emptyDemo, .demoMode, .ready(practice), .practiceUnavailable, .unavailable,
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
    func realMemberUsesNewerTimesOnlyWithRealKey(realKey: Bool) async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        let member = CareWidgetFile.Member(user: UUID(), log: UUID(), join: UUID())
        var key = try widgetAccess(member)
        key.real = realKey
        let local = WidgetSnapshot(
          summary: Core.Summary(events: [
            CareEvent(date: now, kind: .diaper(.wet)),
            CareEvent(date: now, kind: .pumpStart),
          ]),
          generatedAt: now)
        let generation = UUID()
        let sources = CareWidgetProvider.Sources(
          projection: { .real(generation: generation) },
          selection: { .init(mode: .real, member: member) },
          access: { [key] in key },
          fallback: { _ in
            Issue.record("Real widget opened practice fallback")
            return nil
          },
          fetch: { [now] _, _ in
            #expect(realKey)
            return try Self.practiceReply(partnerDiaper: now + 60, failed: false)
          })
        let entry = await CareWidgetProvider(sources: sources, read: { local })
          .refreshedEntry(isPreview: false)
        let snapshot = try #require(entry.content.snapshot)
        #expect(snapshot.practice == false)
        #expect(snapshot.lastDiaper == (realKey ? now + 60 : now))
        #expect(snapshot.lastDiaperKind == (realKey ? nil : .wet))
        #expect(snapshot.runningPumpStart == now)

        // Caught up since: this phone's own snapshot stands, totals included.
        var caughtUp = sources
        caughtUp.known = { [now] asked in
          #expect(asked == member)
          return CareWidgetFile.Known(
            member: asked,
            times: WidgetSnapshot(
              practiceRunningFeedStart: nil, lastFeedStart: nil, lastDiaper: now,
              generatedAt: .distantFuture, practice: false), automaticEstimate: true)
        }
        let own = await CareWidgetProvider(sources: caughtUp, read: { local })
          .refreshedEntry(isPreview: false)
        #expect(own.content.snapshot == local)
      }
    }
  }
#endif

extension WidgetProviderTests {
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
    case partner, failedFetch, secondSave

    var expectedFetches: Int {
      [.pending, .synced, .partner, .failedFetch, .secondSave].contains(self) ? 2 : 1
    }
  }

  @Test(.practiceSync, arguments: RefreshRace.allCases)
  func requestRechecksEnrollmentAndLocalWritesAfterNetworkWait(race: RefreshRace) async throws {
    let member = CareWidgetFile.Member(user: UUID(), log: UUID(), join: UUID())
    let selected = Mutex<CareWidgetFile.Selection?>(
      .init(mode: .membershipPractice, member: member))
    let access = try widgetAccess(member)
    let previous = WidgetSnapshot(
      practiceRunningFeedStart: nil, lastFeedStart: nil, lastDiaper: now - 60,
      generatedAt: now - 60)
    let saved = WidgetSnapshot(
      practiceRunningFeedStart: nil, lastFeedStart: now, lastDiaper: now - 60, generatedAt: now)
    let local = Mutex<CareWidgetFile.Fallback?>(
      .init(member: member, snapshot: previous, hasPendingUploads: false))
    let fetches = Mutex(0)
    let sources = CareWidgetProvider.Sources(
      projection: { .real(generation: member.log) },
      selection: { selected.withLock { $0 } },
      access: { race == .revoked && fetches.withLock { $0 > 0 } ? nil : access },
      fallback: { scope in
        #expect(scope == member)
        if (race == .unreadable || race == .revoked) && fetches.withLock({ $0 > 0 }) {
          throw CocoaError(.fileReadNoPermission)
        }
        return local.withLock { $0 }
      },
      fetch: { url, key in
        #expect(url == access.endpoint && key == access.key)
        let attempt = fetches.withLock { count in
          count += 1
          return count
        }
        if attempt > 1 {
          return try Self.followUp(race, local: local, member: member, snapshot: previous)
        }
        switch race {
        case .switchLog:
          selected.withLock { $0?.member = .init(user: member.user, log: UUID(), join: UUID()) }
        case .signedOut:
          selected.withLock { $0 = nil }
        case .removed:
          local.withLock { $0 = nil }
        case .pending, .synced, .partner, .failedFetch, .secondSave:
          local.withLock {
            $0 = .init(member: member, snapshot: saved, hasPendingUploads: race == .pending)
          }
        case .unreadable, .revoked, .unchanged: break
        }
        return try Self.practiceReply(failed: race == .failedFetch)
      })
    let result = await refreshedPractice(sources)
    #expect(fetches.withLock { $0 } == race.expectedFetches)
    checkRefresh(result, race: race, previous: previous, saved: saved)
  }

  private func widgetAccess(_ member: CareWidgetFile.Member) throws -> WidgetCredentials.Access {
    let endpoint = try #require(URL(string: "https://example.invalid/functions/v1/widget-summary"))
    return WidgetCredentials.Access(
      device: UUID(), user: member.user, log: member.log, join: member.join, endpoint: endpoint,
      key: Data(repeating: 0, count: 32))
  }

  private func refreshedPractice(_ sources: CareWidgetProvider.Sources) async -> CareWidgetEntry {
    await CareWidgetProvider(sources: sources) {
      Issue.record("Membership request opened the real snapshot")
      return nil
    }.refreshedEntry(isPreview: false)
  }

  private static func followUp(
    _ race: RefreshRace, local: borrowing Mutex<CareWidgetFile.Fallback?>,
    member: CareWidgetFile.Member, snapshot: WidgetSnapshot
  ) throws -> PracticeWidgetTimes {
    if race == .secondSave {
      local.withLock { $0 = .init(member: member, snapshot: snapshot, hasPendingUploads: false) }
    }
    return try practiceReply(
      partnerDiaper: race == .partner ? snapshot.generatedAt + 120 : nil,
      failed: race == .synced || race == .failedFetch)
  }

  private static func practiceReply(
    partnerDiaper: Date? = nil, failed: Bool
  ) throws -> PracticeWidgetTimes {
    if failed { throw URLError(.timedOut) }
    let updated = partnerDiaper.map { Int64($0.timeIntervalSince1970 * 1000) }
    let json =
      #"{"last_feed_at_ms":null,"last_diaper_at_ms":\#(updated.map { String($0) } ?? "null"),"#
      + #""nursing_since_ms":null,"updated_at_ms":\#(updated ?? 3)}"#
    return try JSONDecoder().decode(PracticeWidgetTimes.self, from: Data(json.utf8))
  }

  private func checkRefresh(
    _ result: CareWidgetEntry, race: RefreshRace, previous: WidgetSnapshot, saved: WidgetSnapshot
  ) {
    switch race {
    case .pending, .synced, .failedFetch:
      #expect(result.content.snapshot == saved)
    case .secondSave:
      #expect(result.content.snapshot == previous)
    case .partner:
      #expect(result.content.snapshot?.lastDiaper == saved.generatedAt + 60)
    case .unchanged:
      #expect(result.isEmptyPractice)
    case .switchLog, .signedOut, .removed, .unreadable, .revoked:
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
    #expect(entry.timeline.entries[1...60].allSatisfy { $0.content.snapshot == snapshot })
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
