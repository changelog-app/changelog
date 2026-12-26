import Foundation
import Synchronization
import Testing

@testable import Core

@MainActor
struct QuickLogRecoveryTests {
  // Drop the first N writes before verification. Later writes verify normally.
  private func journal(at url: URL, dropping count: Int) -> Journal {
    let remaining = Mutex(count)
    return Journal(url: url) { url, offset in
      let file = try FileHandle(forUpdating: url)
      defer { try? file.close() }
      if remaining.withLock({ left in
        guard left > 0 else { return false }
        left -= 1
        return true
      }) {
        try file.truncate(atOffset: offset)
        return Data()
      }
      try file.seek(toOffset: offset)
      return try file.readToEnd() ?? Data()
    }
  }

  @Test(arguments: [CareEvent.Kind.diaper(.wet), .bottle(amount: nil)])
  func retryOfMissingEntryAppendsOriginalExactlyOnce(kind: CareEvent.Kind) async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let store = QuickLogStore(journal: journal(at: url, dropping: 1), publisher: .discarding)
      await store.refresh()
      let event = CareEvent(kind: kind)
      #expect(await !store.save(event))
      let afterFailure = try await env.journal.load()
      #expect(afterFailure.isEmpty)
      #expect(store.failures == [event])

      #expect(await store.retry(event.id))
      #expect(store.banner == .saved(event))
      #expect(store.failures.isEmpty)
      #expect(await !store.retry(event.id))
      let afterRetry = try await env.journal.load()
      #expect(afterRetry == [event])
      #expect(store.savedCount == 1)
    }
  }

  @Test func stopWhileTwoEntriesPendingThenRetryAndDiscardOutOfOrder() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let start = CareEvent(kind: .nursingStart(side: .left))
      try await env.journal.append(start)
      let store = QuickLogStore(journal: journal(at: url, dropping: 2), publisher: .discarding)
      await store.refresh()
      let diaper = CareEvent(kind: .diaper(.wet))
      let bottle = CareEvent(kind: .bottle(amount: nil))
      #expect(await !store.save(diaper))
      #expect(await !store.save(bottle))
      let stop = CareEvent(kind: .nursingStop(startID: start.id))
      #expect(await store.save(stop))
      #expect(store.summary?.openNursing == nil)
      #expect(store.failures == [diaper, bottle])
      #expect(store.banner == .saved(stop))

      #expect(await store.retry(bottle.id))
      #expect(store.banner == .saved(bottle))
      #expect(store.failures == [diaper])
      await store.discard(diaper.id)
      #expect(store.banner == .saved(bottle))
      #expect(store.failures.isEmpty)
      #expect(store.savedCount == 2)
      #expect(try await env.journal.load() == [start, stop, bottle])
    }
  }

  @Test(arguments: [true, false])
  func newerSessionActivityInvalidatesOldStartOrSwitch(retryStart: Bool) async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let start = CareEvent(kind: .nursingStart(side: .left))
      if !retryStart { try await env.journal.append(start) }
      let store = QuickLogStore(journal: journal(at: url, dropping: 1), publisher: .discarding)
      await store.refresh()
      let pending = CareEvent(
        kind: retryStart
          ? .nursingStart(side: .both) : .nursingSwitch(startID: start.id, side: .both))
      #expect(await !store.save(pending))
      if retryStart {
        try await env.journal.append(start)
        try await env.journal.append(CareEvent(kind: .nursingStop(startID: start.id)))
      } else {
        try await env.journal.append(
          CareEvent(kind: .nursingSwitch(startID: start.id, side: .right)))
        try await env.journal.append(
          CareEvent(kind: .nursingSwitch(startID: start.id, side: .left)))
      }
      let bytes = try Data(contentsOf: url)
      #expect(await !store.retry(pending.id))
      #expect(store.failures.isEmpty)
      #expect(store.resultID == pending.id)
      #expect(store.banner == .rejected("This session changed. Check Timeline."))
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func staleStopRetryLeavesReplacementRunning() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let start = CareEvent(kind: .pumpStart)
      try await env.journal.append(start)
      let store = QuickLogStore(journal: journal(at: url, dropping: 1), publisher: .discarding)
      await store.refresh()
      let stop = CareEvent(kind: .pumpStop(startID: start.id))
      #expect(await !store.save(stop))
      let landed = CareEvent(kind: .pumpStop(startID: start.id))
      let replacement = CareEvent(kind: .pumpStart)
      try await env.journal.append(landed)
      try await env.journal.append(replacement)
      #expect(await !store.retry(stop.id))
      guard case .staleStop = store.banner else {
        Issue.record("Expected a harmless stale stop")
        return
      }
      #expect(store.resultID == stop.id)
      #expect(store.failures.isEmpty)
      #expect(store.summary?.openPump == replacement)
      #expect(try await env.journal.load() == [start, landed, replacement])
    }
  }

  @Test(arguments: [true, false])
  func discardDoesNotUndoOrConfirmLandedWrite(readable: Bool) async throws {
    let unverified: @Sendable (URL, UInt64) throws -> Data = { _, _ in Data() }
    try await CareShortcutsTests.withEnvironment(readBack: unverified) { env, url in
      let probe = SnapshotProbe()
      let store = QuickLogStore(journal: env.journal, publisher: probe.publisher())
      await store.refresh()
      let diaper = CareEvent(kind: .diaper(.wet))
      #expect(await !store.save(diaper))
      if !readable { try Data("invalid\n".utf8).write(to: url) }
      let bytes = try Data(contentsOf: url)
      await store.discard(diaper.id)
      #expect(store.failures.isEmpty)
      #expect(store.banner == (readable ? .alreadySaved : .unreadable))
      #expect(store.phase == (readable ? .ready : .unavailable))
      #expect((store.summary != nil) == readable)
      #expect(probe.calls.count == (readable ? 4 : 2))
      #expect(store.savedCount == 0)
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func refreshReconcilesOnlyLandedRemovalsAndKeepsExpectations() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let first = CareEvent(kind: .diaper(.wet))
      let second = CareEvent(kind: .diaper(.mixed))
      try await env.journal.append(first)
      try await env.journal.append(second)
      let store = QuickLogStore(journal: journal(at: url, dropping: 2), publisher: .discarding)
      await store.refresh()
      let original = try #require(store.entries.first { $0.id == first.id })
      let later = try #require(store.entries.first { $0.id == second.id })
      let firstID = UUID()
      let secondID = UUID()
      #expect(
        await !store.correct(
          first.id, replacement: nil, expecting: original.value, eventID: firstID))
      #expect(
        await !store.correct(second.id, replacement: nil, expecting: later.value, eventID: secondID)
      )
      let failures = store.failures
      try #require(failures.map(\.id) == [firstID, secondID])
      try await env.journal.append(failures[1])
      try await env.journal.append(
        CareEvent(
          kind: .correction(entryID: first.id, replacement: .diaper(date: first.date, kind: .dirty))
        ))
      try await env.journal.append(
        CareEvent(kind: .correction(entryID: first.id, replacement: original.value)))
      await store.refresh()
      #expect(store.failures == [failures[0]])
      #expect(store.banner == .saved(failures[1]))
      #expect(store.undoEntry == later)
      #expect(await !store.retry(firstID))
      #expect(store.failures.isEmpty)
      #expect(store.resultID == firstID)
      #expect(store.banner == .rejected("This entry changed. Reopen it to see the latest details."))
      #expect(store.undoEntry == later)
      #expect(try await env.journal.load().count == 5)
    }
  }

  @Test func pendingUndoCannotOverwriteLaterEdit() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let store = QuickLogStore(journal: env.journal, publisher: .discarding)
      await store.refresh()
      #expect(await store.save(.diaper(.wet)))
      let original = try #require(store.entries.first)
      #expect(await store.correct(original.id, replacement: nil, expecting: original.value))
      let removed = try Data(contentsOf: url)
      try Data("invalid\n".utf8).write(to: url)
      #expect(await !store.undo())
      let pending = try #require(store.failures.first)
      try removed.write(to: url)
      await store.refresh()
      #expect(store.undoEntry == nil)
      #expect(await !store.undo())
      #expect(try Data(contentsOf: url) == removed)

      try await env.journal.append(
        CareEvent(kind: .correction(entryID: original.id, replacement: original.value)))
      let edited = Entry.diaper(date: original.value.date, kind: .dirty)
      #expect(await store.correct(original.id, replacement: edited, expecting: original.value))
      let bytes = try Data(contentsOf: url)
      #expect(await !store.retry(pending.id))
      #expect(store.banner == .rejected("This entry changed. Reopen it to see the latest details."))
      #expect(store.resultID == pending.id)
      #expect(store.entries.first?.value == edited)
      #expect(store.undoEntry == nil)
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func lateConfirmationOfLandedRemovalCannotOfferUndoForRestoredEntry() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      try await env.journal.append(CareEvent(kind: .diaper(.wet)))
      let journal = Journal(url: url) { _, _ in Data() }
      let store = QuickLogStore(journal: journal, publisher: .discarding)
      await store.refresh()
      let original = try #require(store.entries.first)
      #expect(await !store.correct(original.id, replacement: nil, expecting: original.value))
      // #279 choice A: only Undo (the removed value) restores a landed removal.
      try await env.journal.append(
        CareEvent(kind: .correction(entryID: original.id, replacement: original.value)))
      await store.refresh()
      #expect(store.failures.isEmpty)
      #expect(store.entries.first?.value == original.value)
      #expect(store.undoEntry == nil)
      #expect(await !store.undo())
      #expect(try await env.journal.load().count == 3)
    }
  }
}

extension QuickLogRecoveryTests {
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
        try #require(stopped == "Nursing stopped. Under 1 minute.")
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

  @Test func backdatedSaveUsesSecondsBeforeNextMinuteTick() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let tick = Date(timeIntervalSince1970: 36_000)
    let saveTime = tick.addingTimeInterval(37)
    let store = QuickLogStore(
      source: .local(journal), widgetPublisher: .discarding, clock: { saveTime })
    await store.refresh()
    #expect(await store.save(.diaper(.wet), at: saveTime.addingTimeInterval(-900)))
    let date = try #require(store.summary?.lastDiaper?.date)
    #expect(FeedText.ago(date, now: store.journalNow(tick: tick)) == "15min ago")
    let nextTick = tick.addingTimeInterval(60)
    #expect(store.journalNow(tick: nextTick) == nextTick)
    #expect(FeedText.ago(date, now: store.journalNow(tick: nextTick)) == "15min ago")
  }

  @Test(arguments: [true, false])
  func pumpAmountRetryCannotOverwriteEditedPump(timed: Bool) async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let end = Date.now.addingTimeInterval(-60)
      let start = CareEvent(date: end.addingTimeInterval(-60), kind: .pumpStart)
      let pump = CareEvent(
        date: end, kind: timed ? .pumpStop(startID: start.id) : .pump(amount: nil, duration: 60))
      if timed { try await env.journal.append(start) }
      try await env.journal.append(pump)
      let store = QuickLogStore(journal: journal(at: url, dropping: 1), publisher: .discarding)
      await store.refresh()
      let original = try #require(store.entries.first)
      let amount = Volume(value: 2, unit: .fluidOunces)
      let pending = CareEvent(kind: .pumpAmount(stopID: pump.id, amount: amount))
      #expect(await !store.save(pending))
      let edited = Entry.pump(
        end: pump.date, amount: Volume(value: 3, unit: .fluidOunces), duration: 60)
      #expect(await store.correct(original.id, replacement: edited, expecting: original.value))
      let bytes = try Data(contentsOf: url)
      #expect(await !store.retry(pending.id))
      #expect(store.entries.first?.value == edited)
      #expect(store.failures.isEmpty)
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test(arguments: [true, false])
  func backdatedStartRetryRejectsNewOverlap(pump: Bool) async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let date = Date.now.addingTimeInterval(-120)
      let nursing = CareEvent(date: date.addingTimeInterval(-120), kind: .nursingStart(side: nil))
      if !pump {
        try await env.journal.append(nursing)
        try await env.journal.append(
          CareEvent(date: date.addingTimeInterval(-60), kind: .nursingStop(startID: nursing.id)))
      }
      let store = QuickLogStore(journal: journal(at: url, dropping: 1), publisher: .discarding)
      await store.refresh()
      let pending = CareEvent(date: date, kind: pump ? .pumpStart : .nursingStart(side: nil))
      #expect(await !store.save(pending))
      let end = date.addingTimeInterval(60)
      if pump {
        try await env.journal.append(CareEvent(date: end, kind: .pump(amount: nil, duration: 90)))
      } else {
        let edited = Entry.nursing(start: nursing.date, end: end, side: nil)
        try await env.journal.append(
          CareEvent(kind: .correction(entryID: nursing.id, replacement: edited)))
      }
      let bytes = try Data(contentsOf: url)
      #expect(await !store.retry(pending.id))
      #expect(store.failures.isEmpty)
      #expect(store.summary?.openNursing == nil)
      #expect(store.summary?.openPump == nil)
      #expect(try Data(contentsOf: url) == bytes)
    }
  }
}
