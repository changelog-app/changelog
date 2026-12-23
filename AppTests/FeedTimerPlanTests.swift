import Core
import Foundation
import Testing

struct FeedTimerPlanTests {
  private let author = UUID()
  private let other = UUID()
  private let now = Date()

  @Test func missingPreferenceIsOnAndOffPersists() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(defaults.liveActivityEnabled)
    defaults.set(false, forKey: "liveActivityEnabled")
    #expect(UserDefaults(suiteName: suite)?.liveActivityEnabled == false)
  }

  @Test func enablingSkipsBothRunningTimersUntilClose() {
    let nursing = CareEvent(kind: .nursingStart(side: nil))
    let pump = CareEvent(kind: .pumpStart)
    let running = [nursing, pump]
    var visibility = FeedTimerPlan.Visibility()
    visibility.reconcile(.init(running), enabled: false)
    visibility.reconcile(.init(running), enabled: true)
    let timers = [
      existing("feed", session: nursing.id, by: nursing.id),
      existing("pump", session: pump.id, by: pump.id),
    ]
    let resumed = FeedTimerPlan(
      projection: .init(running), existing: timers, practiceAuthor: nil, now: now,
      skipped: visibility.skipped)
    #expect(resumed.end == ["feed", "pump"])
    #expect(resumed.start.isEmpty)

    let stop = CareEvent(kind: .nursingStop(startID: nursing.id))
    let stopped = running + [stop]
    visibility.reconcile(.init(stopped), enabled: true)
    #expect(visibility.skipped == [pump.id])
    let fresh = CareEvent(kind: .nursingStart(side: nil))
    let undo = CareEvent(kind: .stopUndone(stopID: stop.id))
    for (next, expected) in [(fresh, fresh.id), (undo, nursing.id)] {
      let projection = FeedTimerPlan.Projection(stopped + [next])
      let plan = FeedTimerPlan(
        projection: projection, existing: [], practiceAuthor: nil, now: now,
        skipped: visibility.skipped)
      #expect(plan.start.map(\.id) == [expected])
      let denied = FeedTimerPlan(
        projection: projection, existing: [], practiceAuthor: nil, now: now,
        skipped: visibility.skipped, authorized: false)
      #expect(denied.start.isEmpty)
      #expect(denied.disabled == [expected])
    }
  }

  @Test func latePracticePushWhileOffStaysDismissedAfterEnabling() {
    let nursing = CareEvent(kind: .nursingStart(side: nil), by: author)
    var visibility = FeedTimerPlan.Visibility()
    let dismissed = visibility.dismiss(nursing.id.uuidString, enabled: false)
    #expect(dismissed)
    let duplicate = visibility.dismiss(nursing.id.uuidString, enabled: true)
    #expect(duplicate)
    let plan = FeedTimerPlan(
      projection: .init([nursing]),
      existing: [existing("late", session: nursing.id, by: author)],
      practiceAuthor: author, localStarts: [nursing.id], now: now, skipped: visibility.skipped)
    #expect(plan.end == ["late"])
    #expect(plan.start.isEmpty)
    let denied = FeedTimerPlan(
      projection: .init([nursing]), existing: [], practiceAuthor: author,
      localStarts: [nursing.id], now: now, authorized: false)
    #expect(denied.start.isEmpty)
    #expect(denied.disabled == [nursing.id])
  }

  @Test func realMergeKeepsOneRemoteTimerAndRegistersOnlyLocalNursing() {
    let remote = CareEvent(kind: .nursingStart(side: nil), by: other)
    let local = CareEvent(kind: .nursingStart(side: nil), by: author)
    let pump = CareEvent(kind: .pumpStart, by: author)
    let projection = FeedTimerPlan.Projection([local, remote, pump])
    let eligible = FeedTimerPlan.tokenSessions(projection.open, realAuthor: author)
    #expect(eligible == [local.id])
    let token = FeedTimerPlan.eligibleToken(
      sessionID: local.id.uuidString, byID: local.id.uuidString, practiceAuthor: author,
      practiceSessions: eligible, practice: false)
    #expect(token == local.id)
    let plan = FeedTimerPlan(
      projection: projection,
      existing: [
        existing("first", session: remote.id, by: other),
        existing("duplicate", session: remote.id, by: other),
      ], practiceAuthor: nil, localStarts: [local.id], now: now, sharedReal: true)
    #expect(plan.keep.map(\.0) == ["first"])
    #expect(plan.end == ["duplicate"])
    #expect(plan.start.map(\.id) == [local.id])
    let legacy = FeedTimerPlan(
      projection: .init([CareEvent(kind: .nursingStart(side: nil))]),
      existing: [], practiceAuthor: nil, now: now, sharedReal: true, merged: true)
    #expect(legacy.start.isEmpty)
  }

  @Test func foregroundRestoresOnlyMissingTimersFromCurrentEnrollment() {
    let nursing = CareEvent(kind: .nursingStart(side: nil), by: author)
    let pump = CareEvent(kind: .pumpStart, by: author)
    let partner = CareEvent(kind: .nursingStart(side: nil), by: other)
    let projection = FeedTimerPlan.Projection([nursing, pump, partner], realAuthor: author)
    let missing = FeedTimerPlan(
      projection: projection, existing: [], practiceAuthor: nil, now: now,
      sharedReal: true)
    #expect(Set(missing.start.map(\.id)) == [nursing.id, pump.id])

    let restored = FeedTimerPlan(
      projection: projection, existing: [existing("running", session: nursing.id, by: nursing.id)],
      practiceAuthor: nil, now: now, sharedReal: true)
    #expect(restored.keep.map(\.0) == ["running"])
    #expect(restored.start.map(\.id) == [pump.id])
  }

  @Test func tokenUploadRequiresPracticeProjectionAndLocalStarter() {
    let session = UUID()
    func token(_ id: UUID, by starter: UUID) -> UUID? {
      FeedTimerPlan.eligibleToken(
        sessionID: id.uuidString, byID: starter.uuidString, practiceAuthor: author,
        practiceSessions: [session])
    }
    #expect(token(session, by: author) == session)
    #expect(token(session, by: other) == nil)
    #expect(token(UUID(), by: author) == nil)
    #expect(token(session, by: session) == nil)
  }

  @Test func localPumpStartsAtLowerRelevanceWithoutAnUploadableToken() throws {
    let pump = CareEvent(kind: .pumpStart, by: author)
    let nursing = CareEvent(kind: .nursingStart(side: nil), by: author)
    let projection = FeedTimerPlan.Projection([pump, nursing])
    let plan = FeedTimerPlan(
      projection: projection, existing: [], practiceAuthor: nil, now: now)
    let session = try #require(plan.start.first { $0.id == pump.id })
    #if canImport(ActivityKit)
      #expect(FeedTimers.content(for: session)?.relevanceScore == 50)
    #endif

    let remote = FeedTimerPlan(
      projection: projection, existing: [], practiceAuthor: other, now: now)
    #expect(remote.start.isEmpty)
    let eligible = FeedTimerPlan.tokenSessions(projection.open)
    func token(for id: UUID) -> UUID? {
      FeedTimerPlan.eligibleToken(
        sessionID: id.uuidString, byID: author.uuidString, practiceAuthor: author,
        practiceSessions: eligible)
    }
    #expect(token(for: session.id) == nil)
    #expect(token(for: nursing.id) == nursing.id)
  }

  @Test func pushBeforeMergeSurvivesButDuplicateAndExpiredUnknownEnd() {
    let remote = UUID()
    let timers = [
      existing("first", session: remote, by: other),
      existing("second", session: remote, by: other),
      existing("stale", session: UUID(), by: other, stale: now),
    ]
    let result = FeedTimerPlan(
      projection: .init([]), existing: timers, practiceAuthor: author, now: now)
    #expect(result.end == ["second", "stale"])
    #expect(result.start.isEmpty)
  }

  @Test func mergeEndsClosedAndDeletedButNeverStartsRemoteOrTouchesPrivateTimer() {
    let root = CareEvent(kind: .nursingStart(side: nil), by: other)
    let pump = CareEvent(kind: .pumpStart, by: author)
    let stillOpen = CareEvent(kind: .nursingStart(side: nil), by: other)
    let events = [
      root, pump, stillOpen, CareEvent(kind: .nursingStop(startID: root.id), by: other),
      CareEvent(
        kind: .correction(entryID: pump.id, replacement: nil, observed: [pump.id]), by: author),
    ]
    let timers = [
      existing("closed", session: root.id, by: other),
      existing("deleted", session: pump.id, by: author),
      existing("private", session: root.id, by: root.id),
    ]
    let result = FeedTimerPlan(
      projection: .init(events), existing: timers, practiceAuthor: author, now: now)
    #expect(result.end == ["closed", "deleted"])
    #expect(result.start.isEmpty)
  }

  @Test func verifiedUndoOnOtherPhoneStartsOnlyOnAuthoringPhone() {
    let start = CareEvent(kind: .nursingStart(side: nil), by: author)
    let stop = CareEvent(kind: .nursingStop(startID: start.id), by: other)
    let undo = CareEvent(kind: .stopUndone(stopID: stop.id), by: other)
    let events = [start, stop, undo]
    let id = FeedTimerPlan.Projection.localStart(after: undo, in: events)
    let local = FeedTimerPlan(
      projection: .init(events), existing: [], practiceAuthor: other,
      localStarts: Set([id].compactMap { $0 }), now: now)
    let merged = FeedTimerPlan(
      projection: .init(events), existing: [], practiceAuthor: author, now: now)
    #expect(local.start.map(\.id) == [start.id])
    #expect(merged.start.isEmpty)
    let replacement = FeedTimerPlan(
      projection: .init(events),
      existing: [
        existing("original", session: start.id, by: author),
        existing("newChannel", session: start.id, by: other),
      ], practiceAuthor: author, now: now)
    #expect(replacement.end == ["original"])
  }

  private func existing(
    _ id: String, session: UUID, by author: UUID, stale: Date? = nil
  ) -> FeedTimerPlan.Existing {
    .init(
      activityID: id, sessionID: session.uuidString, byID: author.uuidString,
      staleDate: stale ?? now.addingTimeInterval(60))
  }
}
