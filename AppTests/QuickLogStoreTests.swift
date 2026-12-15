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

  @Test func rejectedStaleStartClearsBannerAndReloadsRunningFeed() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    #expect(await store.save(.diaper(.wet)))
    let diaper = try #require(store.summary?.lastDiaper)
    #expect(store.banner == .saved(diaper))

    let env = ShortcutEnvironment(journal: journal, defaults: .standard) {
      await CareLog.commit($0, journal: $1, publisher: .discarding)
    }
    #expect(await StartNursingIntent().reply(env: env) == "Feed saved on this iPhone.")
    let events = try await journal.load()
    let start = try #require(Summary(events: events).openNursing)
    #expect(store.summary?.openNursing == nil)
    #expect(await !store.save(.nursingStart(side: nil)))
    #expect(store.summary?.openNursing == start)
    #expect(store.banner == nil)
    #expect(store.phase == .ready)
    #expect(store.savedCount == 1)
    #expect(store.failedCount == 0)
    #expect(try await journal.load() == events)
  }

  @Test func verifiedSaveReloadsExternalJournalEntry() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    let bottle = CareEvent(kind: .bottle(amount: nil))
    #expect(await CareLog.commit(bottle, journal: journal, publisher: .discarding) == .saved)
    #expect(store.summary?.lastBottle == nil)

    #expect(await store.save(.diaper(.wet)))
    let diaper = try #require(store.summary?.lastDiaper)
    #expect(store.banner == .saved(diaper))
    #expect(store.summary?.lastBottle == bottle)
    #expect(try await journal.load() == [bottle, diaper])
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
