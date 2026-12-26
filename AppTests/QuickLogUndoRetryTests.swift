import Foundation
import Synchronization
import Testing

@testable import Core

extension QuickLogUndoTests {
  @Test func retriedRemovalThatWritesNowGetsItsOwnWindow() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let clock = ManualClock()
      let store = QuickLogStore(
        source: .local(env.journal), widgetPublisher: .discarding, undoClock: clock.clock())
      await store.refresh()
      #expect(await store.save(.diaper(.dirty)))
      let retried = try #require(store.entries.first)
      let bytes = try Data(contentsOf: url)
      try Data("invalid\n".utf8).write(to: url)
      #expect(await !store.correct(retried.id, replacement: nil, expecting: retried.value))
      let failure = try #require(store.failures.first)
      try bytes.write(to: url)
      await store.refresh()
      #expect(store.entries.contains(retried))

      let other = try await removeDiaper(in: store)
      let stale = try #require(store.activeUndo)
      clock.now = .seconds(7)
      #expect(await store.retry(failure.id))
      #expect(store.undoEntry == retried)
      #expect(await !store.undo(offerID: stale.id))
      #expect(!store.entries.contains(other))
      clock.now = .milliseconds(14_900)
      #expect(await store.undo())
      #expect(store.entries.contains(retried) && !store.entries.contains(other))
    }
  }

  @Test func failedUndoKeepsItsReasonWhileAnotherSaveRuns() async throws {
    try await CareShortcutsTests.withEnvironment { _, url in
      let (started, signal) = AsyncStream<Void>.makeStream()
      let release = DispatchSemaphore(value: 0)
      let pauseNextRead = Mutex(false)
      let journal = Journal(url: url) { url, offset in
        let pause = pauseNextRead.withLock { next in
          defer { next = false }
          return next
        }
        if pause {
          signal.yield()
          _ = release.wait(timeout: .now() + 5)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: offset)
        return try file.readToEnd() ?? Data()
      }
      let store = QuickLogStore(
        source: .local(journal), widgetPublisher: .discarding, undoClock: ManualClock().clock())
      await store.refresh()
      _ = try await removeDiaper(in: store)
      let bytes = try Data(contentsOf: url)
      try Data("invalid\n".utf8).write(to: url)
      #expect(await !store.undo())
      try bytes.write(to: url)
      await store.refresh()
      let failed = try #require(store.undoStatus)
      guard case .failed = failed else { throw CancellationError() }
      #expect(store.canUndo)

      var turns = started.makeAsyncIterator()
      pauseNextRead.withLock { $0 = true }
      let save = Task { await store.save(.diaper(.dirty)) }
      _ = await turns.next()
      #expect(store.phase == .working && store.undoStatus == failed && !store.canUndo)
      release.signal()
      #expect(await save.value)
      #expect(store.undoStatus == failed && store.canUndo)

      pauseNextRead.withLock { $0 = true }
      let undo = Task { await store.undo() }
      _ = await turns.next()
      #expect(store.undoStatus == .running && !store.canUndo)
      release.signal()
      #expect(await undo.value)
      #expect(store.undoStatus == nil)
    }
  }
}
