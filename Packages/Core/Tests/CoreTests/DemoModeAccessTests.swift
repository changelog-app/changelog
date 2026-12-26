import Foundation
import Testing

@testable import Core

private actor EntryStatus {
  private(set) var didReturn = false

  func markReturned() { didReturn = true }
}

struct DemoModeAccessTests {
  @Test func staleAccessCannotUseJournalOrPublishAcrossTransitions() async throws {
    try await withJournalFile { url in
      let store = DemoModeStore(applicationSupport: url.deletingLastPathComponent())
      let real = try await store.access()
      let realEvent = CareEvent(kind: .note("Synthetic real fixture"))
      _ = try await store.withJournal(real) { try $0.append(realEvent) }
      let file = HuckleberryFile(
        entries: [], duplicateRows: 0, runningFeeds: 0, diaperSizes: 0,
        diaperColors: 0, diaperConsistencies: 0)
      let preview = try await store.withJournal(real) { try $0.previewImport(file) }

      let session = try await store.beginEntry(wasSignedIn: false)
      try await store.seed(session.id)
      try await store.activate(session.id)
      let demo = try await store.access()
      await #expect(throws: DemoModeStore.Failure.staleSession) {
        try await store.withJournal(real) { try $0.load() }
      }
      await #expect(throws: DemoModeStore.Failure.staleSession) {
        try await store.withJournal(real) { try $0.append(realEvent) }
      }
      await #expect(throws: DemoModeStore.Failure.staleSession) {
        try await store.withJournal(real) { try $0.upgradeGrowthStorage() }
      }
      await #expect(throws: JournalError.invalidLocation) {
        try await store.withJournal(demo) { try $0.restore([realEvent]) }
      }
      await #expect(throws: JournalError.invalidLocation) {
        try await store.withJournal(demo) { try $0.confirmImport(preview) }
      }
      let demoOnly = CareEvent(kind: .diaper(.mixed))
      _ = try await store.withJournal(demo) { try $0.append(demoOnly) }
      let samples = try await store.withJournal(demo) { try $0.load() }
      #expect(samples.contains(demoOnly))
      #expect(!samples.contains(realEvent))

      try await store.beginExit(session.id)
      await #expect(throws: DemoModeStore.Failure.staleSession) {
        try await store.perform(demo) { Issue.record("Stale effect ran") }
      }
      try await store.eraseWorkspace(session.id)
      try await store.finishCleanup(session.id)
      let restored = try await store.access()
      #expect(restored != real)
      #expect(try await store.withJournal(restored) { try $0.load() } == [realEvent])
      for stale in [real, demo] {
        await #expect(throws: DemoModeStore.Failure.staleSession) {
          try await store.withJournal(stale) { try $0.restore([demoOnly]) }
        }
      }
    }
  }

  @Test func entryPersistsBeforeDrainingAndRejectsNewJournalTurns() async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      let group = directory.appendingPathComponent("Group", isDirectory: true)
      let store = DemoModeStore(applicationSupport: directory, appGroupSupport: group)
      let real = try await store.access()
      let (entered, signal) = AsyncStream<Void>.makeStream()
      let release = DispatchSemaphore(value: 0)
      let journalTurn = Task {
        try await store.withJournal(real) { journal in
          signal.yield()
          signal.finish()
          guard release.wait(timeout: .now() + .seconds(10)) == .success else {
            throw CancellationError()
          }
          return try journal.load()
        }
      }
      var iterator = entered.makeAsyncIterator()
      _ = await iterator.next()
      defer { release.signal() }
      let status = EntryStatus()
      let entry = Task {
        let session = try await store.beginEntry(wasSignedIn: false)
        await status.markReturned()
        return session
      }
      let reopened = DemoModeStore(applicationSupport: directory)
      let pending = try await waitForEntry(in: store)
      #expect(try await reopened.current() == pending)
      #expect(pending.phase == .entering)
      #expect(try DemoModeProjection.read(in: group) == .demo(sessionID: pending.id))
      #expect(!(await status.didReturn))
      await #expect(throws: DemoModeStore.Failure.transitionInProgress) {
        try await store.seed(pending.id)
      }
      await #expect(throws: DemoModeStore.Failure.staleSession) {
        try await store.withJournal(real) { try $0.load() }
      }

      release.signal()
      await #expect(throws: DemoModeStore.Failure.staleSession) {
        try await journalTurn.value
      }
      #expect(try await entry.value == pending)
      try await store.seed(pending.id)
      try await store.activate(pending.id)
    }
  }

  @Test func endingWaitsForReservedJournalTurnAndRejectsLateResult() async throws {
    try await withJournalFile { url in
      let store = DemoModeStore(applicationSupport: url.deletingLastPathComponent())
      let session = try await store.beginEntry(wasSignedIn: false)
      try await store.seed(session.id)
      try await store.activate(session.id)
      let demo = try await store.access()
      let (entered, signal) = AsyncStream<Void>.makeStream()
      let release = DispatchSemaphore(value: 0)
      let operation = Task {
        try await store.withJournal(demo) { journal in
          signal.yield()
          signal.finish()
          guard release.wait(timeout: .now() + .seconds(30)) == .success else {
            throw CancellationError()
          }
          return try journal.load()
        }
      }
      var iterator = entered.makeAsyncIterator()
      _ = await iterator.next()
      do {
        try await store.beginExit(session.id)
        await #expect(throws: DemoModeStore.Failure.transitionInProgress) {
          try await store.eraseWorkspace(session.id)
        }
        await #expect(throws: DemoModeStore.Failure.staleSession) {
          try await store.withJournal(demo) { try $0.load() }
        }
      } catch {
        release.signal()
        try await store.waitForDrain(session.id)
        throw error
      }
      release.signal()
      await #expect(throws: DemoModeStore.Failure.staleSession) {
        try await operation.value
      }
      try await store.eraseWorkspace(session.id)
      try await store.finishCleanup(session.id)
    }
  }

  @Test func launchProjectionReconcilesAndInvalidatesPreviousRealGeneration() async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      let group = directory.appendingPathComponent("Group", isDirectory: true)
      let store = DemoModeStore(applicationSupport: directory, appGroupSupport: group)
      let real = try await store.reconcileProjection()
      #expect(try DemoModeProjection.read(in: group) == real)
      let session = try await store.beginEntry(wasSignedIn: false)
      let demo = DemoModeProjection.demo(sessionID: session.id)
      #expect(try DemoModeProjection.read(in: group) == demo)
      try await store.seed(session.id)

      try DemoModeProjection.unavailable.write(in: group)
      let reopened = DemoModeStore(applicationSupport: directory, appGroupSupport: group)
      #expect(try await reopened.current()?.phase == .entering)
      #expect(try await reopened.reconcileProjection() == demo)
      try await reopened.activate(session.id)
      #expect(try DemoModeProjection.read(in: group) == demo)
      try await reopened.beginExit(session.id)
      #expect(try DemoModeProjection.read(in: group) == demo)
      let ending = DemoModeStore(applicationSupport: directory, appGroupSupport: group)
      #expect(try await ending.reconcileProjection() == demo)
      try await reopened.eraseWorkspace(session.id)
      #expect(try DemoModeProjection.read(in: group) == demo)
      try await reopened.finishCleanup(session.id)
      #expect(try DemoModeProjection.read(in: group) == demo)
      let cleaned = DemoModeStore(applicationSupport: directory, appGroupSupport: group)
      let restored = try await cleaned.reconcileProjection()
      #expect(try DemoModeProjection.read(in: group) == restored)
      #expect(restored != real)
    }
  }

  @Test func failedEntryProjectionLeavesDurableAndBlockedEntry() async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let group = directory.appendingPathComponent("Group")
      try Data().write(to: group)
      let store = DemoModeStore(applicationSupport: directory, appGroupSupport: group)
      await #expect(throws: (any Error).self) {
        try await store.beginEntry(wasSignedIn: false)
      }
      let relaunched = DemoModeStore(applicationSupport: directory)
      let session = try #require(try await relaunched.current())
      #expect(session.phase == .entering)
      await #expect(throws: DemoModeStore.Failure.transitionInProgress) {
        try await relaunched.access()
      }
      try await relaunched.eraseWorkspace(session.id)
      try await relaunched.finishCleanup(session.id)
      #expect(try await relaunched.current() == nil)
    }
  }

  @Test func failedActivationProjectionKeepsEntryRecoverableAfterFailedCleanup() async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      let group = directory.appendingPathComponent("Group", isDirectory: true)
      let store = DemoModeStore(applicationSupport: directory, appGroupSupport: group)
      let entry = try await store.beginEntry(wasSignedIn: true)
      try await store.seed(entry.id)
      let projection = group.appendingPathComponent("DemoMode/mode.json")
      try FileManager.default.removeItem(at: projection)
      try FileManager.default.createDirectory(at: projection, withIntermediateDirectories: false)
      await #expect(throws: (any Error).self) {
        try await store.activate(entry.id)
      }
      await #expect(throws: DemoModeStore.Failure.workspaceNotErased) {
        try await store.finishCleanup(entry.id)
      }
      let relaunched = DemoModeStore(applicationSupport: directory, appGroupSupport: group)
      #expect(try await relaunched.current() == entry)
      try FileManager.default.removeItem(at: projection)
      #expect(try await relaunched.reconcileProjection() == .demo(sessionID: entry.id))
      try await relaunched.eraseWorkspace(entry.id)
      try await relaunched.finishCleanup(entry.id)
      #expect(try await relaunched.current() == nil)
    }
  }

  private func waitForEntry(in store: DemoModeStore) async throws -> DemoModeStore.Session {
    for _ in 0..<1_000 {
      if let session = try await store.current() { return session }
      try await Task.sleep(for: .milliseconds(2))
    }
    throw DemoModeStore.Failure.transitionInProgress
  }
}
