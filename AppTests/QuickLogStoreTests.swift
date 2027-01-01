import Foundation
import Synchronization
import Testing

@testable import Core

extension SnapshotPublisher {
  static let discarding = Self(write: { _ in }, reload: {})

  func publish(_ events: [CareEvent]) {
    publish(RestoredSnapshot((events: events, newerEntries: .none)))
  }
}

@MainActor
struct QuickLogStoreTests {
  @Test(arguments: [true, false])
  func stoppedFeedRejectsStaleDraftOrRetriedDelete(retryDelete: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "events.jsonl")
    let journal = Journal(url: url)
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    #expect(await store.save(.nursingStart(side: .left)))
    let original = try #require(store.entries.first)
    if retryDelete {
      let bytes = try Data(contentsOf: url)
      try Data("invalid\n".utf8).write(to: url)
      #expect(await !store.correct(original.id, replacement: nil, expecting: original.value))
      #expect(store.phase == .unavailable)
      try bytes.write(to: url)
    }

    let stop = CareEvent(kind: .nursingStop(startID: original.id))
    try await journal.append(stop)
    if retryDelete {
      let failed = try #require(store.failures.first)
      #expect(await !store.retry(failed.id))
      #expect(store.resultID == failed.id)
    } else {
      let draft = Entry.nursing(
        start: original.value.date.addingTimeInterval(-60), end: nil, side: .left)
      #expect(await !store.correct(original.id, replacement: draft, expecting: original.value))
    }
    #expect(store.banner == .rejected("This entry changed. Reopen it to see the latest details."))
    #expect(store.phase == .ready)
    #expect(store.undoEntry == nil)
    #expect(store.summary?.openNursing == nil)
    #expect(try await journal.load().count == 2)

    let finished = try #require(store.entries.first)
    #expect(await store.correct(finished.id, replacement: nil, expecting: finished.value))
    #expect(store.undoEntry == finished)
    #expect(await store.undo())
    #expect(store.entries == [finished])
    let history = try await journal.load()
    try #require(history.count == 4)
    #expect(
      history[2].kind
        == .correction(entryID: finished.id, replacement: nil, observed: [finished.id, stop.id]))
    #expect(
      history[3].kind
        == .correction(
          entryID: finished.id, replacement: finished.value,
          observed: [finished.id, stop.id, history[2].id]))
  }

  @Test func staleStopPreservesNewSession() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    #expect(await store.save(.nursingStart(side: .left)))
    let original = try #require(store.summary?.openNursing)
    let replacement = CareEvent(kind: .nursingStart(side: .right))
    try await journal.append(CareEvent(kind: .nursingStop(startID: original.id)))
    try await journal.append(replacement)

    #expect(await !store.save(.nursingStop(startID: original.id)))
    guard case .staleStop = store.banner else {
      Issue.record("Expected a harmless stale stop")
      return
    }
    #expect(store.savedCount == 1)
    #expect(store.summary?.openNursing == replacement)
    #expect(try await journal.load().count == 3)
  }

  @Test func unconfirmedStopAndItsUndoLandOnceEach() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "events.jsonl")
    let nursing = CareEvent(kind: .nursingStart(side: .both))
    try await Journal(url: url).append(nursing)
    let journal = Journal(url: url) { _, _ in Data() }
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    #expect(store.summary?.openNursing == nursing)
    #expect(await !store.save(.nursingStop(startID: nursing.id)))
    let failedStop = try #require(store.failures.first)
    #expect(store.summary?.openNursing == nil)
    #expect(await store.retry(failedStop.id))
    #expect(await !store.save(.stopUndone(stopID: failedStop.id)))
    let failedUndo = try #require(store.failures.first)
    #expect(await store.retry(failedUndo.id))
    #expect(store.summary?.openNursing == nursing)
    #expect(try await journal.load().count == 3)
  }

  /// The update to a version without a pumping timer, seen from the app.
  @Test func anOldRunningPumpOpensAsAFinishedEntry() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let pump = CareEvent(date: .now - 1800, kind: .pumpStart)
    let nursing = CareEvent(date: .now - 600, kind: .nursingStart(side: .left))
    try await journal.appendUnchecked(pump, nursing)
    for _ in 0..<2 {
      let store = QuickLogStore(journal: journal, publisher: .discarding)
      await store.refresh()
      #expect(store.summary?.openSessions.map(\.id) == [nursing.id])
      let entry = try #require(store.entries.first { $0.id == pump.id })
      #expect(entry.value == .pump(end: pump.date, amount: nil, duration: nil))
      #expect(store.canDeleteFromTimeline(pump.id))
      #expect(try await journal.load().count == 3)
    }
  }

  @Test func bottleChoiceUsesLastEffectiveJournalBottle() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let probe = SnapshotProbe()
    let store = QuickLogStore(journal: journal, publisher: probe.publisher())
    await store.refresh()
    #expect(store.lastMilkType == nil)
    #expect(await store.save(.bottle(amount: nil, milk: .formula)))
    #expect(
      await CareLog.saveBottle(amount: nil, milk: nil, journal: journal, publisher: .discarding)
        == .saved)
    await store.refresh()
    let bottle = try #require(store.summary?.lastBottle)
    #expect(bottle.kind == .bottle(amount: nil, milk: .formula))
    let amount = Volume(value: 20, unit: .milliliters)
    #expect(await store.correct(bottle.id, replacement: .bottle(date: bottle.date, amount: amount)))
    #expect(probe.snapshot?.lastFeed?.amount == 20)
    #expect(store.lastMilkType == nil)
    #expect(await store.correct(bottle.id, replacement: nil))
    #expect(store.lastMilkType == .formula)
    #expect(probe.snapshot?.lastFeed?.amount == nil)
    #expect(await store.undo())
    #expect(probe.snapshot?.lastFeed?.amount == 20)
  }

  @Test func bottleSaveKeepsTheSuppliedTimestampAndExplicitlyEmptyMilk() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    #expect(await store.save(.bottle(amount: nil, milk: .formula)))
    let date = Date(timeIntervalSince1970: 1_797_705_060)
    let id = UUID()
    #expect(await store.saveBottle(amount: nil, milk: nil, at: date, id: id))
    let saved = try await journal.load().first { $0.id == id }
    #expect(saved?.date == date)
    #expect(saved?.kind == .bottle(amount: nil, milk: nil))
  }

  @Test func addingAmountUpdatesOnlyThePumpShownInTheSheet() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    let start = CareEvent(date: .now - 600, kind: .pumpStart)
    let stop = CareEvent(date: .now - 60, kind: .pumpStop(startID: start.id))
    try await journal.appendUnchecked(start, stop)
    let newer = CareEvent(kind: .pump(amount: nil, duration: nil))
    try await journal.append(newer)
    await store.refresh()
    let amount = Volume(value: 3, unit: .fluidOunces)
    #expect(await store.save(.pumpAmount(stopID: stop.id, amount: amount)))
    #expect(store.summary?.lastPump?.id == newer.id)
    #expect(store.summary?.lastPump?.value == .pump(end: newer.date, amount: nil, duration: nil))
    #expect(
      store.entries.first { $0.id == start.id }?.value
        == .pump(end: stop.date, amount: amount, duration: stop.date.timeIntervalSince(start.date)))
    #expect(try await journal.load().count == 4)
  }

}

extension QuickLogStoreTests {
  @Test func concurrentVerifiedSavesLeaveBothTimesInLastSnapshot() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let probe = SnapshotProbe()
    let publisher = probe.publisher()
    let bottle = CareEvent(kind: .bottle(amount: nil))
    let diaper = CareEvent(kind: .diaper(.wet))
    async let first = CareLog.commit(bottle, journal: journal, publisher: publisher)
    async let second = CareLog.commit(diaper, journal: journal, publisher: publisher)
    let results = await [first, second]
    #expect(results.map(\.result) == [.saved, .saved])
    let calls = probe.calls
    #expect(calls.count == 4)
    #expect(calls.suffix(2) == [.write(feed: bottle.date, diaper: diaper.date), .reload])
  }

  @Test func snapshotWriteFailureDoesNotRejectVerifiedSaveOrReloadWidget() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let probe = SnapshotProbe()
    let store = QuickLogStore(journal: journal, publisher: probe.publisher(failingWrite: true))
    await store.refresh()
    #expect(await store.save(.diaper(.wet)))
    let diaper = try #require(store.summary?.lastDiaper)
    #expect(store.banner == .saved(diaper))
    #expect(store.phase == .ready)
    #expect(store.savedCount == 1)
    #expect(store.failedCount == 0)
    #expect(
      probe.calls == [.write(feed: nil, diaper: nil), .write(feed: nil, diaper: diaper.date)])
  }

  @Test func verifiedSaveReloadsJournal() async throws {
    try await CareShortcutsTests.withEnvironment { env, _ in
      let store = QuickLogStore(journal: env.journal, publisher: .discarding)
      await store.refresh()
      let reply = try await LogBottleIntent().reply(env: env)
      try #require(reply == "Bottle saved.")
      #expect(store.summary?.lastBottle == nil)

      #expect(await store.save(.diaper(.wet)))
      let diaper = try #require(store.summary?.lastDiaper)
      let bottle = try #require(store.summary?.lastBottle)
      #expect(store.banner == .saved(diaper))
      #expect(store.entries.count == 2)
      #expect(try await env.journal.load() == [bottle, diaper])
    }
  }

  @Test func retryAfterTargetDisappearsDoesNotBlockLogging() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "events.jsonl")
    let journal = Journal(url: url)
    let bottle = CareEvent(kind: .bottle(amount: nil))
    try await journal.append(bottle)
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    try Data("invalid\n".utf8).write(to: url)
    #expect(await !store.correct(bottle.id, replacement: nil))
    #expect(store.phase == .unavailable)
    try FileManager.default.removeItem(at: url)
    let failed = try #require(store.failures.first)
    #expect(await !store.retry(failed.id))
    #expect(store.phase == .ready)
    #expect(store.banner == .rejected("This entry couldn't be found."))
    #expect(store.undoEntry == nil)
    #expect(await store.save(.diaper(.wet)))
    #expect(try await journal.load().count == 1)
  }

  @Test func landedDeleteKeepsOriginalForUndoAfterRetry() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "events.jsonl")
    let bottle = CareEvent(kind: .bottle(amount: nil))
    try await Journal(url: url).append(bottle)
    let journal = Journal(url: url) { _, _ in Data() }
    let probe = SnapshotProbe()
    let store = QuickLogStore(journal: journal, publisher: probe.publisher())
    await store.refresh()
    let launched: [SnapshotProbe.Call] = [.write(feed: bottle.date, diaper: nil), .reload]
    #expect(probe.calls == launched)
    let original = try #require(store.entries.first)
    #expect(await !store.correct(bottle.id, replacement: nil))
    #expect(store.summary?.lastBottle == nil)
    #expect(store.undoEntry == nil)
    #expect(probe.calls == launched)
    let failed = try #require(store.failures.first)
    #expect(await store.retry(failed.id))
    let removed = launched + [.write(feed: nil, diaper: nil), .reload]
    #expect(probe.calls == removed)
    #expect(store.savedCount == 1)
    #expect(store.summary?.lastBottle == nil)
    #expect(store.undoEntry == original)
    #expect(try await journal.load().count == 2)

    #expect(await !store.undo())
    #expect(probe.calls == removed)
    await store.refresh()
    #expect(probe.calls == removed + [.write(feed: bottle.date, diaper: nil), .reload])
    #expect(store.undoEntry == nil)
    #expect(store.entries == [original])
    #expect(store.summary?.lastBottle == bottle)
    #expect(try await journal.load().count == 3)
  }

  @Test(arguments: [true, false])
  func retryConfirmsOriginalEntryOnce(writeLanded: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "events.jsonl")
    let journal = writeLanded ? Journal(url: url) { _, _ in Data() } : Journal(url: url)
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    if !writeLanded {
      try Data("invalid\n".utf8).write(to: url)
    }

    let saved = await store.save(.diaper(.wet))
    #expect(!saved)
    let original = try #require(store.failures.first)
    #expect(store.savedCount == 0)
    #expect(store.failedCount == 1)

    if !writeLanded {
      let retried = await store.retry(original.id)
      #expect(!retried)
      #expect(store.phase == .unavailable)
      #expect(store.savedCount == 0)
      #expect(try Data(contentsOf: url) == Data("invalid\n".utf8))
      // Simulate storage becoming readable again, without the pending entry.
      try FileManager.default.removeItem(at: url)
      await store.refresh()
      #expect(store.phase == .ready)
      #expect(store.failures == [original])
    }

    let confirmed = await store.retry(original.id)
    #expect(confirmed)
    #expect(store.banner == .saved(original))
    #expect(store.phase == .ready)
    let repeated = await store.retry(original.id)
    #expect(!repeated)
    await store.refresh()
    #expect(store.savedCount == 1)
    #expect(try await journal.load() == [original])
  }

  /// Totals, estimate, Trends, widget and export read the store, not the days the list has loaded.
  @Test func daysNotLoadedStillCountEverywhereElse() async throws {
    try await CareShortcutsTests.withEnvironment { env, _ in
      let now = Date(timeIntervalSince1970: 1_797_000_000)
      let events = (0..<40).map { day in
        CareEvent(date: now - Double(40 - day) * 86_400, kind: .bottle(amount: nil))
      }
      for event in events { try await env.journal.append(event) }
      let written = Mutex<WidgetSnapshot?>(nil)
      let publisher = SnapshotPublisher(
        write: { snapshot in written.withLock { $0 = snapshot } }, reload: {})
      let store = QuickLogStore(source: .local(env.journal), widgetPublisher: publisher)
      await store.refresh()
      await publisher.finishPublication()
      let calendar = Calendar.current
      let list = TimelineWindow(now: now, calendar: calendar).loaded(from: store.entries)
      #expect(list.entries.count < 15)
      #expect(store.entries == Timeline(events: events).entries)
      let whole = Summary(events: events)
      #expect(store.summary?.lastBottle == whole.lastBottle)
      let automatic = EstimatePreference.decode(interval: nil, mode: nil, lastFixed: nil)
      #expect(
        store.summary?.nextFeedEstimate(preference: automatic, now: now, calendar: calendar)
          .estimate
          == whole.nextFeedEstimate(preference: automatic, now: now, calendar: calendar).estimate)
      #expect(written.withLock { $0 }?.lastFeed?.date == events.last?.date)
      #expect(try await env.journal.eventsForBackup() == events)
    }
  }
}
