import Core
import Foundation
import Testing

#if DEBUG
  @MainActor
  struct PracticeLiveSyncTests {
    enum Switch { case account, log }

    @Test func syncPassEndsPersistedSharingOnlyAfterConfirmedAbsence() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let transport = ListenerProbe()
      let live = PracticeLiveSync { _, _ in transport }
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in })
      let flow = CaregiverFlow(
        account: account, client: InMemoryMembershipHub().endpoint(userID: UUID()),
        directory: directory, project: "test",
        realJournal: Journal(url: directory.appending(path: "private/events.jsonl")),
        recoveryKey: { id, _, _ in id }, stopSync: { await live.stop() })
      flow.startCreate()
      await flow.submit(name: "Sample")
      let member = try #require(flow.liveMembership)
      let file = CaregiverMembershipFile(directory: directory, project: "test", userID: member.user)
      await live.start(flow: flow, member: member)
      try await wait { live.diagnostics?.lastSync != nil }
      let journal = try flow.selectedJournal()
      let entries = try await journal.load()
      transport.status = .failure(.authentication)
      await live.retry()
      try await wait { live.diagnostics?.lastErrorCode == "authentication" }
      #expect(flow.liveMembership == member && !flow.sharingEnded)
      #expect(try file.read()?.joinID == member.join)

      transport.status = .success(.none)
      await live.retry()
      try await wait { flow.sharingEnded }
      #expect(!live.ready && flow.liveMembership == nil)
      #expect(try file.hasEnded() && file.read() == nil)
      #expect(try await journal.load() == entries)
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

    var status = Result<MembershipStatus, SyncFailure>.success(.active)
    func membership(logID: UUID) async throws -> MembershipStatus { try status.get() }
    func leave(logID: UUID, joinID: UUID) async throws { throw SyncFailure.unauthorized }
    func removeMember(logID: UUID, userID: UUID, joinID: UUID) async throws {
      throw SyncFailure.unauthorized
    }
    func deleteLog(logID: UUID) async throws { throw SyncFailure.unauthorized }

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
      SyncPage(scope: scope, rows: [])
    }

    func putSummary(_ summary: SyncSummary, scope: SyncScope) async throws {}
  }
#endif
