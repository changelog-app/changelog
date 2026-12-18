import Core
import Foundation
import Testing

#if DEBUG
  @MainActor
  struct PracticeLiveSyncTests {
    enum Switch { case account, log }

    @Test func coldPushRestoresOnlyPracticeAndPublishesMergedSnapshot() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      let remote = try row()
      probe.rows = [remote]
      var snapshot: WidgetSnapshot?
      let live = PracticeLiveSync(
        publish: { events in
          let next = WidgetSnapshot(summary: Summary(events: events), generatedAt: .distantPast)
          defer { snapshot = next }
          return next != snapshot
        }, makeTransport: { _, _ in probe })
      let user = UUID()
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {},
        cleanup: { _ in await live.stop() })
      let real = directory.appending(path: "private/events.jsonl")
      let flow = CaregiverFlow(
        account: account, client: InMemoryMembershipHub().endpoint(userID: user),
        directory: directory, project: "test", realJournal: Journal(url: real),
        recoveryKey: { id, _, _ in id })
      let file = CaregiverMembershipFile(directory: directory, project: "test", userID: user)
      var record = CaregiverMembershipRecord(logID: UUID(), joinID: UUID())
      try file.write(record)
      try await flow.restoreForPush()
      #expect(await live.fetch(flow: flow) == .noData)
      #expect(probe.pages == 0 && snapshot == nil)

      record.wasOwner = true
      try file.write(record)
      try await flow.restoreForPush()
      #expect(await live.fetch(flow: flow) == .newData)
      #expect(live.entries.contains { $0.id == remote.cursor.id })
      let event = try #require(live.entries.first { $0.id == remote.cursor.id })
      #expect(snapshot?.lastDiaper == event.date)
      #expect(await live.fetch(flow: flow) == .noData)
      #expect(probe.since == remote.cursor.createdAt.addingTimeInterval(-5))
      #expect(!FileManager.default.fileExists(atPath: real.path))
      probe.revoked = true
      snapshot = nil
      #expect(await live.fetch(flow: flow) == .failed)
      #expect(snapshot == nil)
      try await account.signOut()
      let pages = probe.pages
      try await flow.restoreForPush()
      #expect(await live.fetch(flow: flow) == .noData)
      #expect(probe.pages == pages && snapshot == nil)
    }

    @Test(arguments: [Switch.account, .log])
    func callbacksStayWithTheirListenerAndScope(_ change: Switch) async throws {
      let directory = try FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let transport = ListenerProbe()
      let live = PracticeLiveSync { _, _ in transport }
      let original = SyncScope(accountID: UUID(), logID: UUID())
      let next = SyncScope(
        accountID: change == .account ? UUID() : original.accountID,
        logID: change == .log ? UUID() : original.logID)

      let first = try await launch(live, scope: original, directory: directory, probe: transport)
      let old = try #require(transport.callbacks)
      let journal = try first.selectedJournal()
      transport.callbacks = nil
      let second = try await launch(live, scope: next, directory: directory, probe: transport)
      let active = try #require(transport.callbacks)
      let baseline = try await journal.load()
      let report = try #require(live.diagnostics)
      #expect(report.status == .waiting)
      let stale = try row()
      for (callbacks, scope) in [(old, original), (old, next), (active, original)] {
        await #expect(throws: CancellationError.self) { try await callbacks.subscribed(scope) }
        await #expect(throws: CancellationError.self) {
          try await callbacks.insert(scope, stale)
        }
      }
      #expect(try await journal.load() == baseline)
      #expect(live.entries == baseline)
      #expect(live.diagnostics == report)

      try await active.subscribed(next)
      let accepted = try row()
      try await active.insert(next, accepted)
      try await wait { live.diagnostics?.status == .synced }
      #expect(live.entries.contains { $0.id == accepted.cursor.id })
      let beforeSignOut = try await journal.load()
      #expect(beforeSignOut.contains { $0.id == accepted.cursor.id })

      try await second.account.signOut()
      await #expect(throws: CancellationError.self) { try await active.subscribed(next) }
      await #expect(throws: CancellationError.self) { try await active.insert(next, stale) }
      #expect(!live.ready && live.entries.isEmpty)
      #expect(live.diagnostics == nil)
      #expect(try await journal.load() == beforeSignOut)
    }

    private func launch(
      _ live: PracticeLiveSync, scope: SyncScope, directory: URL, probe: ListenerProbe
    ) async throws -> CaregiverFlow {
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {},
        cleanup: { _ in await live.stop() })
      let flow = CaregiverFlow(
        account: account, client: InMemoryMembershipHub().endpoint(userID: scope.accountID),
        directory: directory, project: "test",
        realJournal: Journal(url: directory.appending(path: "private/events.jsonl")),
        recoveryKey: { id, _, _ in id })
      let member = CaregiverFlow.LiveMembership(
        user: scope.accountID, log: scope.logID, join: UUID())
      flow.eligibleMembership = member
      await live.start(flow: flow, member: member)
      try await wait { probe.callbacks != nil && live.diagnostics?.lastSync != nil }
      return flow
    }

    private func row() throws -> SyncRow {
      let event = CareEvent(kind: .diaper(.wet), by: UUID())
      let bytes = try JSONEncoder().encode(event)
      return try SyncRow(
        cursor: SyncCursor(createdAt: .now, id: event.id),
        line: #require(String(data: bytes, encoding: .utf8)))
    }

    private func wait(until ready: () -> Bool) async throws {
      let end = ContinuousClock.now.advanced(by: .seconds(5))
      while !ready() && ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(5))
      }
      try #require(ready())
    }
  }

  @MainActor
  private final class ListenerProbe: PracticeListeningTransport {
    struct Callbacks {
      let subscribed: @Sendable (SyncScope) async throws -> Void
      let insert: @Sendable (SyncScope, SyncRow) async throws -> Void
    }

    var callbacks: Callbacks?
    var rows = [SyncRow]()
    var pages = 0
    var since: Date?
    var revoked = false

    func listen(
      onSubscribed: @escaping @Sendable (SyncScope) async throws -> Void,
      onInsert: @escaping @Sendable (SyncScope, SyncRow) async throws -> Void
    ) async throws {
      callbacks = Callbacks(subscribed: onSubscribed, insert: onInsert)
      let idle = AsyncStream<Void> { _ in }
      for await _ in idle {}
    }

    func upload(_ lines: [String], scope: SyncScope) async throws -> SyncUploadReceipt {
      SyncUploadReceipt(scope: scope, storedLines: lines, serverTime: nil)
    }

    func page(
      scope: SyncScope, since: Date?, after: SyncCursor?, limit: Int
    ) async throws -> SyncPage {
      pages += 1
      self.since = since
      if revoked { throw SyncFailure.unauthorized }
      return SyncPage(scope: scope, rows: rows)
    }

    func putSummary(_ summary: SyncSummary, scope: SyncScope) async throws {}
  }
#endif
