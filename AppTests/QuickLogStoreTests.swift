import Foundation
import Testing

@testable import Core

extension SnapshotPublisher {
  static let discarding = Self(write: { _ in }, reload: {})
}

@MainActor
struct QuickLogStoreTests {
  @Test func undoBackdatedNursingStartThenStartAndStopWithTap() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()

    let start = CareEvent(date: Date.now - 30 * 60, kind: .nursingStart(side: .both))
    try #require(await store.save(start, radialMinutes: 30))
    #expect(store.radialMinutes(for: start.id) == 30)
    let open = try #require(store.entries.first)
    try #require(await store.correct(open.id, replacement: nil, expecting: open.value))
    #expect(store.summary?.openNursing == nil)
    #expect(store.entries.isEmpty)
    try #require(await store.save(.nursingStart(side: nil)))
    let tapStart = try #require(store.summary?.openNursing)
    #expect(store.radialMinutes(for: tapStart.id) == nil)
    #expect(await store.save(.nursingStop(startID: tapStart.id)))
  }

  @Test(arguments: [true, false])
  func stoppedPumpRejectsStaleDraftOrRetriedDelete(retryDelete: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "events.jsonl")
    let journal = Journal(url: url)
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    #expect(await store.save(.pumpStart))
    let original = try #require(store.entries.first)
    if retryDelete {
      let bytes = try Data(contentsOf: url)
      try Data("invalid\n".utf8).write(to: url)
      #expect(await !store.correct(original.id, replacement: nil, expecting: original.value))
      #expect(store.phase == .unavailable)
      try bytes.write(to: url)
    }

    let stop = CareEvent(kind: .pumpStop(startID: original.id))
    try await journal.append(stop)
    if retryDelete {
      let failed = try #require(store.failures.first)
      #expect(await !store.retry(failed.id))
      #expect(store.resultID == failed.id)
    } else {
      let draft = Entry.pumping(start: original.value.date.addingTimeInterval(-60))
      #expect(await !store.correct(original.id, replacement: draft, expecting: original.value))
    }
    #expect(store.banner == .rejected("This entry changed. Reopen it to see the latest details."))
    #expect(store.phase == .ready)
    #expect(store.undoEntry == nil)
    #expect(store.summary?.openPump == nil)
    #expect(store.pumpAmountTarget(for: original.id) == stop.id)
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

  @Test func staleStopPreservesNewSessionAndOtherTimer() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    #expect(await store.save(.nursingStart(side: .left)))
    #expect(await store.save(.pumpStart))
    let original = try #require(store.summary?.openPump)
    let nursing = try #require(store.summary?.openNursing)
    let replacement = CareEvent(kind: .pumpStart)
    try await journal.append(CareEvent(kind: .pumpStop(startID: original.id)))
    try await journal.append(replacement)

    #expect(await !store.save(.pumpStop(startID: original.id)))
    guard case .staleStop = store.banner else {
      Issue.record("Expected a harmless stale stop")
      return
    }
    #expect(store.savedCount == 2)
    #expect(store.confirmedPumpStop == nil)
    #expect(store.summary?.openPump == replacement)
    #expect(store.summary?.openNursing == nursing)
    #expect(try await journal.load().count == 4)
  }

  @Test func unconfirmedPumpStopOffersAmountAndUndoOnlyAfterRetry() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "events.jsonl")
    let pump = CareEvent(kind: .pumpStart)
    let nursing = CareEvent(kind: .nursingStart(side: .both))
    let writer = Journal(url: url)
    try await writer.append(pump)
    try await writer.append(nursing)
    let journal = Journal(url: url) { _, _ in Data() }
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    #expect(store.summary?.openPump == pump)
    #expect(store.summary?.openNursing == nursing)
    #expect(await !store.save(.pumpStop(startID: pump.id)))
    #expect(store.confirmedPumpStop == nil)
    let failedStop = try #require(store.failures.first)
    #expect(store.summary?.openPump == nil)
    #expect(await store.retry(failedStop.id))
    let stop = try #require(store.confirmedPumpStop)
    #expect(store.pumpAmountTarget(for: pump.id) == stop.id)
    #expect(stop.kind == .pumpStop(startID: pump.id))
    #expect(await !store.save(.stopUndone(stopID: stop.id)))
    #expect(store.confirmedPumpStop == stop)
    let failedUndo = try #require(store.failures.first)
    #expect(await store.retry(failedUndo.id))
    #expect(store.confirmedPumpStop == nil)
    #expect(store.summary?.openPump == pump)
    #expect(store.summary?.openNursing == nursing)
    #expect(!store.resumedNursing)
    #expect(try await journal.load().count == 4)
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

  @Test func addingAmountUpdatesOnlyThePumpShownInTheSheet() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    #expect(await store.save(.pumpStart))
    let start = try #require(store.summary?.openPump)
    #expect(await store.save(.pumpStop(startID: start.id)))
    let stop = try #require(store.confirmedPumpStop)
    let newer = CareEvent(kind: .pump(amount: nil, duration: nil))
    try await journal.append(newer)
    let amount = Volume(value: 3, unit: .fluidOunces)
    #expect(await store.save(.pumpAmount(stopID: stop.id, amount: amount)))
    #expect(store.confirmedPumpStop == nil)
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
    #expect(results == [.saved, .saved])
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

  enum StaleTransition: CaseIterable {
    case alreadyRunning, notRunning, feedChanged
  }

  @Test(arguments: StaleTransition.allCases)
  func staleTransitionReloadsAndReplacesSavedBanner(transition: StaleTransition) async throws {
    try await CareShortcutsTests.withEnvironment { env, _ in
      let store = QuickLogStore(journal: env.journal, publisher: .discarding)
      await store.refresh()
      let staleKind: CareEvent.Kind
      let saved: CareEvent
      switch transition {
      case .alreadyRunning:
        try #require(await store.save(.diaper(.wet)))
        saved = try #require(store.summary?.lastDiaper)
        staleKind = .nursingStart(side: nil)
      case .notRunning, .feedChanged:
        try #require(await store.save(.nursingStart(side: nil)))
        saved = try #require(store.summary?.openNursing)
        staleKind = .nursingStop(startID: saved.id)
      }
      #expect(store.banner == .saved(saved))
      let staleFeed = store.summary?.openNursing
      if transition != .alreadyRunning {
        let stopped = await StopNursingIntent().reply(env: env)
        try #require(stopped == "Nursing stopped. 0 min.")
      }
      if transition != .notRunning {
        let started = await StartNursingIntent().reply(env: env)
        try #require(started == "Feed saved.")
      }
      let events = try await env.journal.load()
      let currentFeed = Summary(events: events).openNursing
      #expect(store.summary?.openNursing == staleFeed)
      #expect(staleFeed != currentFeed)

      #expect(await !store.save(staleKind))
      #expect(store.summary?.openNursing == currentFeed)
      switch transition {
      case .alreadyRunning:
        #expect(store.banner == nil)
      case .notRunning, .feedChanged:
        guard case .staleStop = store.banner else {
          Issue.record("Expected a harmless stale stop")
          return
        }
      }
      #expect(store.phase == .ready)
      #expect(store.savedCount == 1)
      #expect(store.failedCount == 0)
      #expect(try await env.journal.load() == events)
    }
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
}
