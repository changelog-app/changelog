import Core
import Foundation
import Testing

#if DEBUG
  @MainActor
  struct PracticeLiveSyncTests {
    enum Switch { case account, log }

    @Test func restoringTimersAfterArchiveUsesTheSmallerJournal() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      let archived = try row(.nursingStart(side: nil))
      probe.rows = [archived, try row()].sorted { $0.cursor < $1.cursor }
      var projected: [UUID] = []
      let live = PracticeLiveSync(
        reconcileTimers: { events, _, _ in projected = events.map(\.id) },
        makeTransport: { _, _ in probe })
      let member = CaregiverFlow.LiveMembership(user: UUID(), log: UUID(), join: UUID())
      let flow = makeFlow(live, directory: directory, user: member.user)
      flow.eligibleMembership = member
      #expect(await live.fetch(flow: flow) == .newData)
      try #require(live.entries.count > 1)
      #expect(projected.contains(archived.cursor.id))

      let journal = try flow.selectedJournal()
      let replacement = try row()
      try await journal.finishJoin(
        logID: member.log, joinID: member.join, choice: .archive, lines: [replacement.line])
      await live.restoreTimers(flow: flow)
      #expect(live.entries.map(\.id) == [replacement.cursor.id])
      #expect(!projected.contains(archived.cursor.id))
    }

    @Test func practiceFeedStartStopAndUndoUseTheEnrolledJournal() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      let live = PracticeLiveSync { _, _ in probe }
      let flow = try await launch(
        live, scope: SyncScope(accountID: UUID(), logID: UUID()), directory: directory, probe: probe
      )
      let journal = try flow.selectedJournal()
      await live.addPracticeTimer(.nursingStart(side: nil))
      let start = try #require(Timeline(events: live.entries).openSessions.first)
      #expect(start.by == flow.liveMembership?.join)
      await live.addPracticeTimer(.nursingStop(startID: start.id))
      let stop = try #require(live.entries.first { $0.kind == .nursingStop(startID: start.id) })
      #expect(Timeline(events: live.entries).openSessions.isEmpty)
      await live.addPracticeTimer(.stopUndone(stopID: stop.id))
      #expect(Timeline(events: try await journal.load()).openSessions.map(\.id) == [start.id])
      await live.stop()
      let saved = try await journal.load()
      await live.addPracticeTimer(.nursingStart(side: nil))
      #expect(try await journal.load() == saved)
    }

    @Test func deferredRestoreCannotAuthorizeRealWidgetOrDeviceRemoval() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let live = PracticeLiveSync { _, _ in nil }
      let flow = makeFlow(live, directory: directory, user: UUID())
      flow.page = .home
      let (gate, release) = AsyncStream<Void>.makeStream()
      let operation = Task {
        await flow.run("Synthetic wait") { for await _ in gate {} }
      }
      defer { release.finish() }
      try await wait { flow.busy }
      try await flow.restoreForPush()
      #expect(flow.liveMembership == nil && flow.widgetSelectionUnresolved)
      release.finish()
      await operation.value
      try await flow.restoreForPush()
      #expect(!flow.widgetSelectionUnresolved)
    }

    @Test func widgetFailureDoesNotBlockListeningOrInvalidateSavedEntry() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let transport = ListenerProbe()
      var sawPending = false
      let live = PracticeLiveSync(
        publish: { _, _, pending in
          sawPending = sawPending || pending
          throw CocoaError(.fileWriteNoPermission)
        }, makeTransport: { _, _ in transport })
      let flow = try await launch(
        live, scope: SyncScope(accountID: UUID(), logID: UUID()), directory: directory,
        probe: transport)
      await live.addPracticeEntry()
      #expect(live.ready && sawPending && live.saveMessage == "Wet diaper saved on this iPhone.")
      #expect(try await !flow.selectedJournal().load().isEmpty)
      await live.stop()
    }
  }

  extension PracticeLiveSyncTests {
    @Test func coldPushRestoresOnlyPracticeAndPublishesMergedSnapshot() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      let remote = try row()
      probe.rows = [remote]
      var snapshot: WidgetSnapshot?
      let live = PracticeLiveSync(
        publish: { events, _, _ in
          let next = WidgetSnapshot(summary: Summary(events: events), generatedAt: .distantPast)
          defer { snapshot = next }
          return next != snapshot
        }, makeTransport: { _, _ in probe })
      let user = UUID()
      let real = directory.appending(path: "private/events.jsonl")
      let flow = makeFlow(live, directory: directory, user: user)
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
      snapshot = nil
      probe.status = .success(.none)
      #expect(await live.fetch(flow: flow) == .noData)
      #expect(snapshot == nil && flow.sharingEnded && !live.ready)
      #expect(try file.hasEnded() && file.read() == nil)
      #expect(try await flow.selectedJournal().load().contains { $0.id == event.id })
      try await flow.account.signOut()
      let pages = probe.pages
      try await flow.restoreForPush()
      #expect(await live.fetch(flow: flow) == .noData)
      #expect(probe.pages == pages && snapshot == nil)
    }

    @Test(arguments: [SyncFailure.authentication, .unavailable, .unauthorized])
    func failedPushDropsOnlyUnauthorizedEligibility(_ failure: SyncFailure) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      probe.pageFailure = failure
      let live = PracticeLiveSync(
        publish: { _, _, _ in
          Issue.record("Failed push published a snapshot")
          return false
        }, makeTransport: { _, _ in probe })
      let user = UUID()
      let flow = makeFlow(live, directory: directory, user: user)
      let file = CaregiverMembershipFile(directory: directory, project: "test", userID: user)
      let record = CaregiverMembershipRecord(logID: UUID(), joinID: UUID(), wasOwner: true)
      try file.write(record)
      try await flow.restoreForPush()
      let member = try #require(flow.liveMembership)
      #expect(await live.fetch(flow: flow) == .failed)
      #expect(flow.liveMembership == (failure == .unauthorized ? nil : member))
      #expect(try file.read() == record && !file.hasEnded())
      #expect(!flow.sharingEnded)
    }

    @Test(arguments: [MembershipStatus.active, .none])
    func latePushCannotClearReplacementEnrollment(_ status: MembershipStatus) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      var published = false
      let live = PracticeLiveSync(
        publish: { _, _, _ in
          published = true
          return true
        }, makeTransport: { _, _ in probe })
      let user = UUID()
      let flow = makeFlow(live, directory: directory, user: user)
      let file = CaregiverMembershipFile(directory: directory, project: "test", userID: user)
      var record = CaregiverMembershipRecord(logID: UUID(), joinID: UUID())
      record.wasOwner = true
      try file.write(record)
      try await flow.restoreForPush()
      let (gate, release) = AsyncStream<Void>.makeStream()
      probe.beforeMembership = {
        for await _ in gate {}
      }
      probe.status = .success(status)
      probe.pageFailure = .unauthorized
      let fetch = Task { await live.fetch(flow: flow) }
      defer { release.finish() }
      try await wait { probe.checkingMembership }
      let next = CaregiverMembershipRecord(logID: record.logID, joinID: UUID())
      try file.write(next)
      let replacement = CaregiverFlow.LiveMembership(user: user, log: next.logID, join: next.joinID)
      flow.eligibleMembership = replacement
      release.finish()
      #expect(await fetch.value == .noData)
      #expect(flow.liveMembership == replacement && !flow.sharingEnded && !published)
      #expect(try file.read()?.joinID == next.joinID && !file.hasEnded())
    }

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

  }

  extension PracticeLiveSyncTests {
    private func launch(
      _ live: PracticeLiveSync, scope: SyncScope, directory: URL, probe: ListenerProbe
    ) async throws -> CaregiverFlow {
      let flow = makeFlow(live, directory: directory, user: scope.accountID)
      let member = CaregiverFlow.LiveMembership(
        user: scope.accountID, log: scope.logID, join: UUID())
      flow.eligibleMembership = member
      await live.start(flow: flow, member: member)
      try await wait { probe.callbacks != nil && live.diagnostics?.lastSync != nil }
      return flow
    }

    private func makeFlow(_ live: PracticeLiveSync, directory: URL, user: UUID) -> CaregiverFlow {
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {},
        cleanup: { _ in await live.stop() })
      return CaregiverFlow(
        account: account, client: InMemoryMembershipHub().endpoint(userID: user),
        directory: directory, project: "test",
        realJournal: Journal(url: directory.appending(path: "private/events.jsonl")),
        recoveryKey: { id, _, _ in id }, stopSync: { await live.stop() })
    }

    private func row(_ kind: CareEvent.Kind = .diaper(.wet)) throws -> SyncRow {
      let event = CareEvent(kind: kind, by: UUID())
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
    var pageFailure: SyncFailure?

    var status = Result<MembershipStatus, SyncFailure>.success(.active)
    var beforeMembership: (() async -> Void)?
    var checkingMembership = false
    func membership(logID: UUID) async throws -> MembershipStatus {
      checkingMembership = true
      await beforeMembership?()
      return try status.get()
    }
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
      pages += 1
      self.since = since
      if let pageFailure { throw pageFailure }
      return SyncPage(scope: scope, rows: rows)
    }

    func putSummary(_ summary: SyncSummary, scope: SyncScope) async throws {}
  }
#endif
