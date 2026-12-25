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
      let plan = FeedTimerPlan(
        projection: .init(stopped + [next]), existing: [], practiceAuthor: nil, now: now,
        skipped: visibility.skipped)
      #expect(plan.start.map(\.id) == [expected])
    }
  }

  @Test func skippedTimerStaysHiddenWhenMergeContinuesItUnderNewID() {
    let old = CareEvent(kind: .nursingStart(side: nil), by: author)
    let deletion = CareEvent(
      kind: .correction(entryID: old.id, replacement: nil, observed: [old.id]), by: other)
    let moved = CareEvent(kind: .nursingStart(side: nil), by: author)
    let merged = FeedTimerPlan.Projection([old, deletion, moved])
    var hidden = FeedTimerPlan.Visibility(skipped: [old.id])
    hidden.reconcile(merged, enabled: true, moved: moved.id)
    #expect(hidden.skipped == [moved.id])
    var shown = FeedTimerPlan.Visibility()
    shown.reconcile(merged, enabled: true, moved: moved.id)
    #expect(shown.skipped.isEmpty)
  }

  #if canImport(ActivityKit)
    @Test func skipListPersistsWithoutRecreatingErasedJournal() throws {
      let journal = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: journal) }
      let id = UUID()
      let file = TimerVisibilityFile(journal: journal)
      try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
      #expect(file.update { $0.dismiss(id.uuidString, enabled: false) })
      file.update { $0.skipped.insert(UUID()) }
      #expect(file.update { $0.dismiss(id.uuidString, enabled: true) })
      file.update { $0.skipped.removeAll() }
      #expect(file.update { $0.skipped }.isEmpty)

      // The erase lands between reading the list and writing it.
      file.update {
        try? FileManager.default.removeItem(at: journal)
        $0.skipped = [id]
      }
      #expect(try LocalErase.isAbsent(journal))
    }
  #endif

  @Test func realMergeKeepsOneRemoteTimerAndStartsOnlyLocalNursing() {
    let remote = CareEvent(kind: .nursingStart(side: nil), by: other)
    let local = CareEvent(kind: .nursingStart(side: nil), by: author)
    let pump = CareEvent(kind: .pumpStart, by: author)
    let projection = FeedTimerPlan.Projection([local, remote, pump])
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

  @Test func localPumpStartsAtLowerRelevance() throws {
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
