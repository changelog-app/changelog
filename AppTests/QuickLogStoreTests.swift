import Foundation
import Testing

@testable import Core

@MainActor
struct QuickLogStoreTests {
  @Test(arguments: [CareEvent.Kind.growth(GrowthMeasurement()), .note(" \n ")])
  func invalidEntryDoesNotBlockNextSave(kind: CareEvent.Kind) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal)
    await store.refresh()
    #expect(await !store.save(kind))
    #expect(store.phase == .ready)
    guard case .rejected = store.banner else {
      Issue.record("Expected a validation error, not a retry")
      return
    }
    #expect(try await journal.load().isEmpty)
    #expect(await store.save(.note("Synthetic note")))
  }

  @Test func noteChangesStayUnconfirmedUntilVerified() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl")) { _, _ in Data() }
    let store = QuickLogStore(journal: journal)
    await store.refresh()
    let checkup = Date(timeIntervalSinceReferenceDate: 1000)
    #expect(await !store.save(.note("Synthetic first note"), date: checkup))
    #expect(store.entries.isEmpty)
    #expect(store.savedCount == 0)
    #expect(await store.retry())

    let original = try #require(store.entries.first)
    #expect(original.value.date == checkup)
    let edited = Entry.note(date: original.value.date, text: "Synthetic second note")
    #expect(await !store.correct(original.id, replacement: edited))
    #expect(store.entries == [original])
    #expect(store.savedCount == 1)
    #expect(await store.retry())
    #expect(store.entries.first?.value == edited)

    #expect(await !store.correct(original.id, replacement: nil))
    #expect(store.entries.first?.value == edited)
    #expect(store.savedCount == 2)
    #expect(await store.retry())
    #expect(store.entries.isEmpty)
    #expect(store.savedCount == 3)
    #expect(try await journal.load().count == 3)
  }

  @Test func retryAfterTargetDisappearsDoesNotBlockLogging() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "events.jsonl")
    let journal = Journal(url: url)
    let bottle = CareEvent(kind: .bottle(amount: nil))
    try await journal.append(bottle)
    let store = QuickLogStore(journal: journal)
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
    let store = QuickLogStore(journal: journal)
    await store.refresh()
    let original = try #require(store.entries.first)
    #expect(await !store.correct(bottle.id, replacement: nil))
    #expect(store.summary?.lastBottle == bottle)
    #expect(store.undoEntry == nil)
    #expect(await store.retry())
    #expect(store.savedCount == 1)
    #expect(store.summary?.lastBottle == nil)
    #expect(store.undoEntry == original)
    #expect(try await journal.load().count == 2)

    #expect(await !store.undo())
    await store.refresh()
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
    let store = QuickLogStore(journal: journal)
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
