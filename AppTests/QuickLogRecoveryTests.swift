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
      #expect(store.banner == nil)
      #expect(store.failures.isEmpty)
      #expect(store.savedCount == 2)
      #expect(try await env.journal.load() == [start, stop, bottle])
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
    try await CareShortcutsTests.withEnvironment(readBack: { _, _ in Data() }) { env, url in
      let store = QuickLogStore(journal: env.journal, publisher: .discarding)
      await store.refresh()
      let diaper = CareEvent(kind: .diaper(.wet))
      #expect(await !store.save(diaper))
      if !readable { try Data("invalid\n".utf8).write(to: url) }
      let bytes = try Data(contentsOf: url)
      await store.discard(diaper.id)
      #expect(store.failures.isEmpty)
      #expect(store.banner == (readable ? .alreadySaved : .unreadable))
      #expect(store.phase == (readable ? .ready : .unavailable))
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
        await !store.correct(first.id, replacement: nil, expecting: original.value, eventID: firstID))
      #expect(
        await !store.correct(second.id, replacement: nil, expecting: later.value, eventID: secondID))
      let failures = store.failures
      try #require(failures.map(\.id) == [firstID, secondID])
      try await env.journal.append(failures[1])
      try await env.journal.append(
        CareEvent(kind: .correction(entryID: first.id, replacement: .diaper(date: first.date, kind: .dirty))))
      await store.refresh()
      #expect(store.failures == [failures[0]])
      #expect(store.banner == .saved(failures[1]))
      #expect(store.undoEntry == later)
      #expect(await !store.retry(firstID))
      #expect(store.failures.isEmpty)
      #expect(store.resultID == firstID)
      #expect(store.banner == .rejected("This entry changed. Reopen it to see the latest details."))
      #expect(store.undoEntry == later)
      #expect(try await env.journal.load().count == 4)
    }
  }
}
