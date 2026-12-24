import Foundation
import Testing

@testable import Core

struct DemoModeStoreTests {
  enum UnsafeItem: CaseIterable, Sendable {
    case linkedRecord, directoryRecord, linkedRoot, fileRoot
  }

  @Test func completeDemoErasesOnlyTheWorkspaceAndTheNextDemoIsFresh() async throws {
    try await withJournalFile { realURL in
      let directory = realURL.deletingLastPathComponent()
      let real = Journal(url: realURL)
      let realEntry = CareEvent(kind: .note("Synthetic real-journal fixture"))
      try await real.append(realEntry)
      let original = try Data(contentsOf: realURL)

      let store = DemoModeStore(applicationSupport: directory)
      #expect(try await store.current() == nil)
      let session = try await store.beginEntry(wasSignedIn: true, returnLocation: .growth)
      let sampleTime = Date(timeIntervalSince1970: 1_767_614_400)
      try await store.seed(session.id, now: sampleTime)
      try await store.activate(session.id)

      let reopened = DemoModeStore(applicationSupport: directory)
      let active = try #require(try await reopened.current())
      #expect(active.phase == .active)
      #expect(active.id == session.id)
      #expect(active.wasSignedIn == true)
      #expect(active.returnLocation == .growth)

      let workspace = Self.workspace(in: directory)
      let access = try await reopened.access()
      let samples = try await Self.loadSamples(from: reopened, access: access, workspace: workspace)
      try Self.checkSamples(samples, now: sampleTime)
      #expect(!samples.contains { $0.id == realEntry.id })
      let demoEntry = CareEvent(kind: .note("Synthetic demo edit"))
      _ = try await reopened.withJournal(access) { try $0.append(demoEntry) }
      try Data("pending".utf8).write(to: workspace.appendingPathComponent("pending.json"))

      try await reopened.beginExit(session.id)
      await #expect(throws: DemoModeStore.Failure.workspaceNotErased) {
        try await reopened.finishCleanup(session.id)
      }
      try await reopened.eraseWorkspace(session.id)
      try await reopened.finishCleanup(session.id)
      #expect(try await reopened.current() == nil)
      #expect(!FileManager.default.fileExists(atPath: workspace.path))
      #expect(try Data(contentsOf: realURL) == original)
      #expect(try await real.load() == [realEntry])

      let next = try await reopened.beginEntry(wasSignedIn: false)
      #expect(next.id != session.id)
      await #expect(throws: DemoModeStore.Failure.staleSession) {
        try await reopened.seed(session.id, now: sampleTime)
      }
      try await reopened.seed(next.id, now: sampleTime)
      let nextDemo = Journal(url: workspace.appendingPathComponent("events.jsonl"))
      let nextSamples = try await nextDemo.load()
      let oldIDs = Set((samples + [demoEntry]).map(\.id))
      #expect(nextSamples.allSatisfy { !oldIDs.contains($0.id) })
    }
  }

  @Test(arguments: UnsafeItem.allCases)
  func recoveryRemovesUnsafeItemWithoutTouchingLinkTarget(item: UnsafeItem) async throws {
    try await withJournalFile { url in
      let manager = FileManager.default
      let directory = url.deletingLastPathComponent()
      let root = directory.appendingPathComponent("DemoMode")
      let target = directory.appendingPathComponent("Target")
      try manager.createDirectory(at: target, withIntermediateDirectories: true)
      let bytes = Data("Keep this fixture".utf8)
      let targetRecord = target.appendingPathComponent("state.json")
      try StagedWrite().replace(targetRecord, with: bytes)
      let record = root.appendingPathComponent("state.json")
      let group = directory.appendingPathComponent("Group")
      try await Self.installUnsafeItem(item, root: root, target: targetRecord)

      let store = DemoModeStore(applicationSupport: directory, appGroupSupport: group)
      #expect(try await store.reconcileProjection() == .unavailable)
      await #expect(throws: DemoModeStore.Failure.unreadableRecord) {
        try await store.current()
      }
      let recovery = try await store.beginRecovery()
      #expect(recovery.phase == .ending)
      #expect(recovery.wasSignedIn == nil)
      #expect(try DemoModeProjection.read(in: group) == .demo(sessionID: recovery.id))
      let reopened = DemoModeStore(applicationSupport: directory, appGroupSupport: group)
      #expect(try await reopened.current() == recovery)
      await #expect(throws: DemoModeStore.Failure.workspaceNotErased) {
        try await reopened.finishCleanup(recovery.id)
      }
      try await reopened.eraseWorkspace(recovery.id)
      let erased = DemoModeStore(applicationSupport: directory, appGroupSupport: group)
      #expect(try await erased.current() == recovery)
      try await erased.finishCleanup(recovery.id)
      #expect(try await erased.current() == nil)
      #expect(try demoItemType(at: record) == nil)
      if item == .linkedRoot || item == .fileRoot {
        #expect(try demoItemType(at: root) == nil)
      }
      #expect(try Data(contentsOf: targetRecord) == bytes)
    }
  }

  @Test(arguments: [false, true])
  func interruptedEntryCanRollBack(seeded: Bool) async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      let store = DemoModeStore(applicationSupport: directory)
      let session = try await store.beginEntry(wasSignedIn: false)
      if seeded {
        try await store.seed(session.id)
      }
      let reopened = DemoModeStore(applicationSupport: directory)
      #expect(try await reopened.current() == session)
      await #expect(throws: DemoModeStore.Failure.transitionInProgress) {
        try await reopened.beginEntry(wasSignedIn: false)
      }
      try await reopened.eraseWorkspace(session.id)
      #expect(try await reopened.current()?.phase == .entering)
      try await reopened.finishCleanup(session.id)
      #expect(try await reopened.current() == nil)
    }
  }

  @Test(arguments: [false, true])
  func interruptedExitResumesBeforeRealModeReturns(erased: Bool) async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      let store = DemoModeStore(applicationSupport: directory)
      let session = try await store.beginEntry(wasSignedIn: false)
      try await store.seed(session.id)
      try await store.activate(session.id)
      await #expect(throws: DemoModeStore.Failure.staleSession) {
        try await store.eraseWorkspace(session.id)
      }
      try await store.beginExit(session.id)
      if erased {
        try await store.eraseWorkspace(session.id)
      }
      let reopened = DemoModeStore(applicationSupport: directory)
      #expect(try await reopened.current()?.phase == .ending)
      await #expect(throws: DemoModeStore.Failure.staleSession) {
        try await reopened.activate(session.id)
      }
      try await reopened.eraseWorkspace(session.id)
      try await reopened.finishCleanup(session.id)
      #expect(try await reopened.current() == nil)
    }
  }

  @Test(arguments: [false, true])
  func damagedOrMissingRecordCanEndWithoutReturningRealEarly(missing: Bool) async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      let store = DemoModeStore(applicationSupport: directory)
      let session = try await store.beginEntry(wasSignedIn: false)
      try await store.seed(session.id)
      let record = directory.appendingPathComponent("DemoMode/state.json")
      if missing {
        try FileManager.default.removeItem(at: record)
      } else {
        try StagedWrite().replace(record, with: Data("torn".utf8))
      }
      await #expect(throws: DemoModeStore.Failure.unreadableRecord) {
        try await store.access()
      }
      let recovery = try await store.beginRecovery()
      #expect(recovery.phase == .ending)
      #expect(recovery.wasSignedIn == nil)
      let relaunched = DemoModeStore(applicationSupport: directory)
      #expect(try await relaunched.current() == recovery)
      await #expect(throws: DemoModeStore.Failure.workspaceNotErased) {
        try await relaunched.finishCleanup(recovery.id)
      }
      try await relaunched.eraseWorkspace(recovery.id)
      #expect(try await relaunched.current() == recovery)
      try await relaunched.finishCleanup(recovery.id)
      #expect(try await relaunched.current() == nil)
    }
  }

  @Test func incompleteSeedCannotActivate() async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      let store = DemoModeStore(applicationSupport: directory)
      let session = try await store.beginEntry(wasSignedIn: false)
      try await store.seed(session.id)
      let journal = Self.workspace(in: directory).appendingPathComponent("events.jsonl")
      let lines = try Data(contentsOf: journal)
      try StagedWrite().replace(journal, with: lines + Data("{".utf8))
      await #expect(throws: JournalError.verificationFailed) {
        try await store.activate(session.id)
      }
      #expect(try await store.current()?.phase == .entering)
      try await store.eraseWorkspace(session.id)
      try await store.finishCleanup(session.id)
      #expect(try await store.current() == nil)
    }
  }

  private static func workspace(in directory: URL) -> URL {
    directory.appendingPathComponent("DemoMode/Workspace", isDirectory: true)
  }

  private static func checkSamples(_ samples: [CareEvent], now: Date) throws {
    #expect(samples.count == 6)
    #expect(samples.allSatisfy { $0.date < now })
    let bottles = samples.filter {
      $0.kind == .bottle(amount: Volume(value: 120, unit: .milliliters), milk: .formula)
    }
    let lastBottle = try #require(bottles.max { $0.date < $1.date })
    #expect(lastBottle.date == now.addingTimeInterval(-31_200))
    #expect(lastBottle.by == SyncSession.partnerID)
    let diaper = try #require(samples.first { $0.kind == .diaper(.wet) })
    #expect(diaper.date == now.addingTimeInterval(-31_800))
    #expect(diaper.by == SyncSession.partnerID)
  }
}

extension DemoModeStoreTests {
  private static func loadSamples(
    from store: DemoModeStore, access: DemoModeStore.Access, workspace: URL
  ) async throws -> [CareEvent] {
    #if canImport(Darwin)
      var directory = workspace
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try directory.setResourceValues(values)
    #endif
    let samples = try await store.withJournal(access) { try $0.load() }
    #if canImport(Darwin)
      #expect(
        try workspace.resourceValues(forKeys: [.isExcludedFromBackupKey])
          .isExcludedFromBackup == true)
    #endif
    return samples
  }

  private static func installUnsafeItem(_ item: UnsafeItem, root: URL, target: URL) async throws {
    let manager = FileManager.default
    let record = root.appendingPathComponent("state.json")
    switch item {
    case .linkedRecord, .directoryRecord:
      let store = DemoModeStore(applicationSupport: root.deletingLastPathComponent())
      let original = try await store.beginEntry(wasSignedIn: true)
      try await store.seed(original.id)
      try manager.removeItem(at: record)
      if item == .linkedRecord {
        try manager.createSymbolicLink(at: record, withDestinationURL: target)
      } else {
        try manager.createDirectory(at: record, withIntermediateDirectories: false)
        try manager.createSymbolicLink(
          at: record.appendingPathComponent("link"),
          withDestinationURL: target.deletingLastPathComponent())
      }
    case .linkedRoot:
      try manager.createSymbolicLink(
        at: root, withDestinationURL: target.deletingLastPathComponent())
    case .fileRoot:
      try Data().write(to: root)
    }
  }
}
