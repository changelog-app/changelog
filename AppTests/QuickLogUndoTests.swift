import Foundation
import Synchronization
import Testing

@testable import Core

@MainActor
struct QuickLogUndoTests {
  @MainActor
  private final class ManualClock {
    var now: Duration = .zero

    func clock(wake: Bool = true) -> RemovalUndoClock {
      RemovalUndoClock(
        now: { self.now },
        sleep: { deadline in
          if !wake { try await Task.sleep(for: .seconds(60)) }
          while self.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        })
    }

  }

  @Test func deadlineRejectsLateTapBeforeExpiryTaskWakes() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let clock = ManualClock()
      let store = QuickLogStore(
        source: .local(env.journal), widgetPublisher: .discarding,
        undoClock: clock.clock(wake: false))
      await store.refresh()
      let entry = try await removeDiaper(in: store)
      let offer = try #require(store.activeUndo)
      let bytes = try Data(contentsOf: url)
      clock.now = .milliseconds(7900)
      #expect(store.undoEntry == entry)
      clock.now = .seconds(8)
      #expect(store.undoOffer != nil)
      #expect(store.undoEntry == nil)
      #expect(await !store.undo(offerID: offer.id))
      store.updateUndoPresentation(visible: true, assistiveTechnology: true)
      #expect(store.undoEntry == nil)
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func secondRemovalStartsNewWindowAndInvalidatesOldButton() async throws {
    try await CareShortcutsTests.withEnvironment { env, _ in
      let clock = ManualClock()
      let store = QuickLogStore(
        source: .local(env.journal), widgetPublisher: .discarding, undoClock: clock.clock())
      await store.refresh()
      _ = try await removeDiaper(in: store)
      let first = try #require(store.activeUndo)
      clock.now = .seconds(7)
      let second = try await removeDiaper(in: store)
      clock.now = .seconds(8)
      #expect(store.undoEntry == second)
      #expect(await !store.undo(offerID: first.id))
      clock.now = .milliseconds(14_900)
      #expect(store.undoEntry == second)
      clock.now = .seconds(15)
      for _ in 0..<100 where store.undoOffer != nil {
        try await Task.sleep(for: .milliseconds(1))
      }
      #expect(store.undoOffer == nil)
    }
  }

  enum HoldRelease: CaseIterable { case log, leaveTab, turnOff, removeAgain }

  @Test(arguments: HoldRelease.allCases)
  func assistiveTechnologyHoldsUntilRelease(_ release: HoldRelease) async throws {
    try await CareShortcutsTests.withEnvironment { env, _ in
      let clock = ManualClock()
      let store = QuickLogStore(
        source: .local(env.journal), widgetPublisher: .discarding, undoClock: clock.clock())
      await store.refresh()
      store.updateUndoPresentation(visible: true, assistiveTechnology: true)
      let entry = try await removeDiaper(in: store)
      clock.now = .seconds(10)
      #expect(store.undoEntry == entry)
      switch release {
      case .log: #expect(await store.save(.diaper(.dirty)))
      case .leaveTab: store.updateUndoPresentation(visible: false, assistiveTechnology: true)
      case .turnOff: store.updateUndoPresentation(visible: true, assistiveTechnology: false)
      case .removeAgain: #expect(try await removeDiaper(in: store) == store.undoEntry)
      }
      #expect(store.undoEntry != entry)
    }
  }

  @Test func failedUndoSurvivesDeadlineLoggingAndNavigationThenRetriesSameEvent() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let clock = ManualClock()
      let store = QuickLogStore(
        source: .local(env.journal), widgetPublisher: .discarding, undoClock: clock.clock())
      await store.refresh()
      store.updateUndoPresentation(visible: true, assistiveTechnology: true)
      let entry = try await removeDiaper(in: store)
      let bytes = try Data(contentsOf: url)
      try Data("invalid\n".utf8).write(to: url)
      #expect(await !store.undo())
      let failure = try #require(store.failures.first)
      clock.now = .seconds(10)
      store.updateUndoPresentation(visible: false, assistiveTechnology: false)
      try bytes.write(to: url)
      await store.refresh()
      #expect(await store.save(.diaper(.dirty)))
      store.updateUndoPresentation(visible: true, assistiveTechnology: true)
      #expect(store.undoEntry == entry)
      #expect(store.activeUndo?.failureReason != nil)
      #expect(await store.undo())
      #expect(store.undoEntry == nil)
      #expect(store.failures.isEmpty)
      let history = try await env.journal.load()
      #expect(history.filter { $0.id == failure.id } == [failure])
      #expect(store.entries.contains(entry))
    }
  }

  @Test func runningUndoStaysVisibleAfterDeadline() async throws {
    try await CareShortcutsTests.withEnvironment { _, url in
      let (started, signal) = AsyncStream<Void>.makeStream()
      let release = DispatchSemaphore(value: 0)
      let shouldPause = Mutex(false)
      let journal = Journal(url: url) { url, offset in
        if shouldPause.withLock({ $0 }) {
          signal.yield()
          _ = release.wait(timeout: .now() + 5)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: offset)
        return try file.readToEnd() ?? Data()
      }
      let clock = ManualClock()
      let store = QuickLogStore(
        source: .local(journal), widgetPublisher: .discarding, undoClock: clock.clock())
      await store.refresh()
      let entry = try await removeDiaper(in: store)
      shouldPause.withLock { $0 = true }
      let running = Task {
        defer { signal.finish() }
        return await store.undo()
      }
      for await _ in started { break }
      clock.now = .seconds(10)
      #expect(store.undoEntry == entry)
      #expect(store.phase == .working)
      #expect(await !store.undo())
      release.signal()
      #expect(await running.value)
      #expect(store.undoEntry == nil)
    }
  }

  @Test func membershipRoundTripDropsOldOfferAndPendingRetry() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let store = QuickLogStore(journal: env.journal, publisher: .discarding)
      let user = UUID()
      let flow = CaregiverFlow(
        account: SessionAccountService(
          state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in }),
        client: InMemoryMembershipHub().endpoint(userID: user),
        directory: url.deletingLastPathComponent(),
        project: "test", realJournal: env.journal, recoveryKey: { id, _, _ in id })
      store.sharing = flow
      let member = CaregiverFlow.LiveMembership(user: user, log: UUID(), join: UUID())
      flow.eligibleMembership = member
      await store.refresh()
      _ = try await removeDiaper(in: store)
      let oldOffer = try #require(store.activeUndo)
      let bytes = try Data(contentsOf: url)
      try Data("invalid\n".utf8).write(to: url)
      #expect(await !store.undo())
      let pending = try #require(store.failures.first)
      let queuedWrite = try #require(store.removalWrite(store.removalScopes[pending.id]))
      try bytes.write(to: url)
      await store.refresh()
      _ = try await removeDiaper(in: store)
      #expect(store.failures == [pending])
      let latestBytes = try Data(contentsOf: url)
      flow.eligibleMembership = nil
      flow.eligibleMembership = member
      let staleWrite = queuedWrite.perform { true }
      #expect(staleWrite == nil)
      #expect(store.undoEntry == nil)
      #expect(await !store.undo(offerID: oldOffer.id))
      #expect(await !store.retry(pending.id))
      #expect(try Data(contentsOf: url) == latestBytes)
    }
  }

  @Test func undoInsideWindowRestoresOnBothPhones() async throws {
    try await CareShortcutsTests.withEnvironment { _, url in
      let directory = url.deletingLastPathComponent()
      let hub = InMemorySyncHub()
      let first = try SyncSession.practice(
        directory: directory.appending(path: "a"),
        transport: hub.endpoint(phone: SyncSession.youID))
      let second = try SyncSession.practice(
        directory: directory.appending(path: "b"),
        transport: hub.endpoint(phone: SyncSession.partnerID),
        caregiverID: SyncSession.partnerID)
      let clock = ManualClock()
      let store = QuickLogStore(
        source: .practice(first), widgetPublisher: .discarding, undoClock: clock.clock())
      let partner = QuickLogStore(session: second)
      await store.refresh()
      await partner.refresh()
      let entry = try await removeDiaper(in: store)
      await store.syncTask?.value
      await partner.retrySync()
      #expect(!partner.entries.contains(entry))
      clock.now = .milliseconds(7900)
      #expect(await store.undo())
      await store.syncTask?.value
      await partner.retrySync()
      #expect(store.entries.contains(entry))
      #expect(partner.entries.contains(entry))
    }
  }

  private func removeDiaper(in store: QuickLogStore) async throws -> TimelineEntry {
    let event = CareEvent(kind: .diaper(.wet))
    try #require(await store.save(event))
    let entry = try #require(store.entries.first { $0.id == event.id })
    try #require(await store.correct(entry.id, replacement: nil, expecting: entry.value))
    return entry
  }
}

extension QuickLogUndoTests {
  @Test func todayOfferStillExpiresAfterOpeningTimelineWithAssistiveTechnology() async throws {
    try await CareShortcutsTests.withEnvironment { env, _ in
      let clock = ManualClock()
      let store = QuickLogStore(
        source: .local(env.journal), widgetPublisher: .discarding, undoClock: clock.clock())
      await store.refresh()
      store.updateUndoPresentation(visible: false, assistiveTechnology: true)
      let entry = try await removeDiaper(in: store)
      clock.now = .seconds(7)
      store.updateUndoPresentation(visible: true, assistiveTechnology: true)
      #expect(store.undoEntry == entry)
      clock.now = .seconds(8)
      #expect(store.undoEntry == nil)
    }
  }

  @Test func queuedWriteChecksIdentityBeforeItsObserverCanAdvanceTheGeneration() {
    let generation = RemovalGeneration()
    let user = UUID()
    let account = Mutex(user)
    let write = RemovalGeneration.Write(
      generation: generation, expected: generation.advance(),
      accountIsCurrent: { account.withLock { $0 == user } }, undoObservations: nil)
    #expect(write.perform { true } == true)
    account.withLock { $0 = UUID() }
    #expect(write.perform { true } == nil)
  }

  @Test func firstUndoCannotOverwriteAnEditItHasNotSeen() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let clock = ManualClock()
      let store = QuickLogStore(
        source: .local(env.journal), widgetPublisher: .discarding, undoClock: clock.clock())
      await store.refresh()
      let entry = try await removeDiaper(in: store)
      let history = try await env.journal.load()
      let observed = Timeline.observedIDs(for: entry.id, in: history)
      let restore = CareEvent(
        kind: .correction(entryID: entry.id, replacement: entry.value, observed: observed))
      try await env.journal.append(restore)
      let edited = Entry.diaper(date: entry.value.date, kind: .dirty)
      try await env.journal.append(
        CareEvent(
          kind: .correction(
            entryID: entry.id, replacement: edited, observed: observed + [restore.id])))
      let bytes = try Data(contentsOf: url)
      #expect(await !store.undo())
      #expect(store.entries.first?.value == edited)
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func confirmingAnOlderRemovalDoesNotReplaceTheRecentOffer() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let first = CareEvent(kind: .diaper(.wet))
      let second = CareEvent(kind: .diaper(.dirty))
      try await env.journal.append(first)
      try await env.journal.append(second)
      let loseConfirmation = Mutex(true)
      let journal = Journal(url: url) { url, offset in
        let lost = loseConfirmation.withLock { pending in
          defer { pending = false }
          return pending
        }
        if lost { return Data() }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: offset)
        return try file.readToEnd() ?? Data()
      }
      let clock = ManualClock()
      let store = QuickLogStore(
        source: .local(journal), widgetPublisher: .discarding, undoClock: clock.clock())
      await store.refresh()
      let older = try #require(store.entries.first { $0.id == first.id })
      let newer = try #require(store.entries.first { $0.id == second.id })
      #expect(await !store.correct(older.id, replacement: nil, expecting: older.value))
      #expect(await store.correct(newer.id, replacement: nil, expecting: newer.value))
      let offer = try #require(store.activeUndo)
      clock.now = .seconds(7)
      await store.refresh()
      #expect(store.failures.isEmpty)
      #expect(store.activeUndo?.id == offer.id)
      #expect(store.undoEntry == newer)
      clock.now = .seconds(8)
      #expect(store.undoEntry == nil)
    }
  }
}
