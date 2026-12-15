import Foundation
import Synchronization
import Testing

@testable import Core

extension SnapshotPublisher {
  static let discarding = Self(write: { _ in }, reload: {})
}

final class SnapshotProbe: Sendable {
  enum Call: Equatable {
    case write(feed: Date?, diaper: Date?)
    case reload
  }

  private let storage = Mutex<[Call]>([])
  var calls: [Call] { storage.withLock { $0 } }

  func publisher(failingWrite: Bool = false) -> SnapshotPublisher {
    SnapshotPublisher(
      write: { snapshot in
        self.storage.withLock {
          $0.append(.write(feed: snapshot.lastFeedStart, diaper: snapshot.lastDiaper))
        }
        if failingWrite { throw CocoaError(.fileWriteOutOfSpace) }
      },
      reload: { self.storage.withLock { $0.append(.reload) } })
  }
}

@MainActor
struct QuickLogStoreTests {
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
  func staleTransitionReloadsAndClearsBanner(transition: StaleTransition) async throws {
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
        try #require(stopped == "Feed saved on this iPhone.")
      }
      if transition != .notRunning {
        let started = await StartNursingIntent().reply(env: env)
        try #require(started == "Feed saved on this iPhone.")
      }
      let events = try await env.journal.load()
      let currentFeed = Summary(events: events).openNursing
      #expect(store.summary?.openNursing == staleFeed)
      #expect(staleFeed != currentFeed)

      #expect(await !store.save(staleKind))
      #expect(store.summary?.openNursing == currentFeed)
      #expect(store.banner == nil)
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
      try #require(reply == "Bottle saved on this iPhone.")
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
    #expect(store.phase == .retryable)
    try FileManager.default.removeItem(at: url)
    #expect(await !store.retry())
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
    #expect(store.summary?.lastBottle == bottle)
    #expect(store.undoEntry == nil)
    #expect(probe.calls == launched)
    #expect(await store.retry())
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
    guard case .failed(let original) = store.banner else {
      Issue.record("Expected to keep the unconfirmed entry")
      return
    }
    #expect(store.savedCount == 0)
    #expect(store.failedCount == 1)

    if !writeLanded {
      let retried = await store.retry()
      #expect(!retried)
      #expect(store.phase == .unavailable)
      #expect(store.savedCount == 0)
      #expect(try Data(contentsOf: url) == Data("invalid\n".utf8))
      // Simulate storage becoming readable again, without the pending entry.
      try FileManager.default.removeItem(at: url)
      await store.refresh()
      #expect(store.phase == .retryable)
      #expect(store.banner == .failed(original))
    }

    let confirmed = await store.retry()
    #expect(confirmed)
    #expect(store.banner == .saved(original))
    #expect(store.phase == .ready)
    let repeated = await store.retry()
    #expect(!repeated)
    await store.refresh()
    #expect(store.savedCount == 1)
    #expect(try await journal.load() == [original])
  }
}
