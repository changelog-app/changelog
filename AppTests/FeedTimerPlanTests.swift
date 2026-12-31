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
    let other = CareEvent(kind: .nursingStart(side: nil))
    let running = [nursing, other]
    var visibility = FeedTimerPlan.Visibility()
    visibility.reconcile(.init(running), enabled: false)
    visibility.reconcile(.init(running), enabled: true)
    let timers = [
      existing("feed", session: nursing.id),
      existing("other", session: other.id),
    ]
    let resumed = FeedTimerPlan(
      projection: .init(running), existing: timers, now: now,
      skipped: visibility.skipped)
    #expect(resumed.end == ["feed", "other"])
    #expect(resumed.start.isEmpty)

    let stop = CareEvent(kind: .nursingStop(startID: nursing.id))
    let stopped = running + [stop]
    visibility.reconcile(.init(stopped), enabled: true)
    #expect(visibility.skipped == [other.id])
    let fresh = CareEvent(kind: .nursingStart(side: nil))
    let undo = CareEvent(kind: .stopUndone(stopID: stop.id))
    for (next, expected) in [(fresh, fresh.id), (undo, nursing.id)] {
      let plan = FeedTimerPlan(
        projection: .init(stopped + [next]), existing: [], now: now,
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
        existing("first", session: remote.id),
        existing("duplicate", session: remote.id),
      ], localStart: local.id, now: now)
    #expect(plan.keep.map(\.0) == ["first"])
    #expect(plan.end == ["duplicate"])
    #expect(plan.start.map(\.id) == [local.id])
    let legacy = FeedTimerPlan(
      projection: .init([CareEvent(kind: .nursingStart(side: nil))]),
      existing: [], now: now, merged: true)
    #expect(legacy.start.isEmpty)
  }

  @Test func foregroundRestoresOnlyMissingTimersFromCurrentEnrollment() {
    let nursing = CareEvent(kind: .nursingStart(side: nil), by: author)
    let second = CareEvent(kind: .nursingStart(side: nil), by: author)
    let partner = CareEvent(kind: .nursingStart(side: nil), by: other)
    let projection = FeedTimerPlan.Projection([nursing, second, partner], realAuthor: author)
    let missing = FeedTimerPlan(
      projection: projection, existing: [], now: now)
    #expect(Set(missing.start.map(\.id)) == [nursing.id, second.id])

    let restored = FeedTimerPlan(
      projection: projection, existing: [existing("running", session: nursing.id)],
      now: now)
    #expect(restored.keep.map(\.0) == ["running"])
    #expect(restored.start.map(\.id) == [second.id])
  }

  @Test func anOldPumpGetsNoCardAndLosesItsOwn() {
    let pump = CareEvent(kind: .pumpStart, by: author)
    let nursing = CareEvent(kind: .nursingStart(side: nil), by: author)
    let plan = FeedTimerPlan(
      projection: .init([pump, nursing], realAuthor: author),
      existing: [existing("old", session: pump.id)], now: now)
    #expect(plan.start.map(\.id) == [nursing.id])
    #expect(plan.end == ["old"])
  }

  @Test func timerBeforeItsSaveSurvivesButDuplicateAndExpiredUnknownEnd() {
    let unknown = UUID()
    let result = FeedTimerPlan(
      projection: .init([]),
      existing: [
        existing("first", session: unknown), existing("second", session: unknown),
        existing("stale", session: UUID(), stale: now),
      ], now: now)
    #expect(result.end == ["second", "stale"])
    #expect(result.start.isEmpty)
  }

  @Test func mergeEndsClosedAndDeletedButNeverStartsRemote() {
    let root = CareEvent(kind: .nursingStart(side: nil), by: other)
    let deleted = CareEvent(kind: .nursingStart(side: nil), by: author)
    let stillOpen = CareEvent(kind: .nursingStart(side: nil), by: other)
    let events = [
      root, deleted, stillOpen, CareEvent(kind: .nursingStop(startID: root.id), by: other),
      CareEvent(
        kind: .correction(entryID: deleted.id, replacement: nil, observed: [deleted.id]), by: author
      ),
    ]
    let result = FeedTimerPlan(
      projection: .init(events, realAuthor: author),
      existing: [existing("closed", session: root.id), existing("deleted", session: deleted.id)],
      now: now)
    #expect(result.end == ["closed", "deleted"])
    #expect(result.start.isEmpty)
  }

  @Test func undoStartsOnThePhoneThatUndidButNotOnceMerged() {
    let start = CareEvent(kind: .nursingStart(side: nil), by: author)
    let stop = CareEvent(kind: .nursingStop(startID: start.id), by: other)
    let undo = CareEvent(kind: .stopUndone(stopID: stop.id), by: other)
    let events = [start, stop, undo]
    let id = FeedTimerPlan.Projection.localStart(after: undo, in: events)
    let local = FeedTimerPlan(
      projection: .init(events, realAuthor: other), existing: [], localStart: id, now: now)
    let merged = FeedTimerPlan(
      projection: .init(events, realAuthor: author), existing: [], now: now, merged: true)
    #expect(local.start.map(\.id) == [start.id])
    #expect(merged.start.isEmpty)
    // The newest card of a resumed session wins: an older one can still get a delayed end.
    let replacement = FeedTimerPlan(
      projection: .init(events, realAuthor: author),
      existing: [existing("original", session: start.id), existing("newer", session: start.id)],
      now: now)
    #expect(replacement.end == ["original"])
  }

  private func existing(
    _ id: String, session: UUID, stale: Date? = nil
  ) -> FeedTimerPlan.Existing {
    .init(
      activityID: id, sessionID: session.uuidString,
      staleDate: stale ?? now.addingTimeInterval(60))
  }
}
