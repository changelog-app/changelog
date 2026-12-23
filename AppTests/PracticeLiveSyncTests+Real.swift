#if DEBUG
  import Core
  import Foundation
  import Synchronization
  import Testing

  extension PracticeLiveSyncTests {
    @Test func coldRealFetchPublishesOnceWithoutAListener() async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let probe = ListenerProbe()
        probe.rows = [try remoteDiaper()]
        let live = PracticeLiveSync { _, _ in probe }
        let flow = makeFlow(live, directory: directory, user: UUID())
        let journal = try flow.selectedJournal()
        let scope = try flow.scope()
        let record = CaregiverMembershipRecord(logID: UUID(), joinID: UUID(), completed: true)
        let member = flow.binding(scope, record)
        try await journal.finishJoin(
          logID: member.log, joinID: member.join, choice: .add, summary: journal.joinSummary(),
          lines: [], scope: member.scope)
        try scope.file.write(record)
        let snapshots = Mutex<[WidgetSnapshot]>([])
        let publisher = SnapshotPublisher(
          write: { snapshot in snapshots.withLock { $0.append(snapshot) } }, reload: {})
        let store = QuickLogStore(journal: journal, publisher: publisher)
        live.store = store
        try await flow.restoreForPush()
        #expect(await live.fetch(flow: flow) == .newData)
        #expect(await live.fetch(flow: flow) == .noData)
        #expect(store.summary?.lastDiaper?.id == probe.rows.first?.cursor.id)
        #expect(snapshots.withLock { $0.map(\.lastDiaperKind) } == [.dirty])
        #expect(probe.callbacks == nil)
        await live.stop()
      }
    }

    @Test func realMergeProjectsOnceAndLocalWritesWakeTheSameSession() async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let member = CaregiverFlow.LiveMembership(user: UUID(), log: UUID(), join: UUID())
        let probe = ListenerProbe()
        var projections = 0
        let live = PracticeLiveSync(
          publish: { _, _, _ in
            Issue.record("Real journal published a practice snapshot")
            return false
          },
          reconcileTimers: { events, _, _ in
            if !events.isEmpty { projections += 1 }
          },
          makeTransport: { scope, _ in
            #expect(!scope.practice)
            return probe
          })
        let flow = makeFlow(live, directory: directory, user: member.user)
        let journal = try flow.selectedJournal()
        try await journal.finishJoin(
          logID: member.log, joinID: member.join, choice: .add, summary: journal.joinSummary(),
          lines: [], scope: member.scope)
        flow.eligibleMembership = member
        let snapshots = Mutex<[WidgetSnapshot]>([])
        let publisher = SnapshotPublisher(
          write: { snapshot in snapshots.withLock { $0.append(snapshot) } }, reload: {})
        let store = QuickLogStore(journal: journal, publisher: publisher)
        live.store = store
        await store.refresh()
        await publisher.finishPublication()
        snapshots.withLock { $0.removeAll() }
        await live.start(flow: flow, member: member)
        try await wait { probe.callbacks != nil && live.diagnostics?.lastSync != nil }
        let callbacks = try #require(probe.callbacks)
        try await callbacks.subscribed(member.scope)
        let row = try remoteDiaper()
        let practice = SyncScope(accountID: member.user, logID: member.log)
        await #expect(throws: CancellationError.self) { try await callbacks.insert(practice, row) }
        try await callbacks.insert(member.scope, row)
        try await callbacks.insert(member.scope, row)
        await publisher.finishPublication()
        #expect(store.entries.map(\.id) == [row.cursor.id])
        #expect(projections == 1)
        #expect(snapshots.withLock { $0.map(\.lastDiaperKind) } == [.dirty])
        #expect(await live.addPracticeEntry() == nil)
        try await checkLocalSaves(store, member: member)
        await live.stop()
      }
    }

    private func remoteDiaper() throws -> SyncRow {
      let remote = CareEvent(kind: .diaper(.dirty), by: UUID())
      let line = try #require(String(data: try JSONEncoder().encode(remote), encoding: .utf8))
      return SyncRow(cursor: SyncCursor(createdAt: .now, id: remote.id), line: line)
    }

    private func checkLocalSaves(
      _ store: QuickLogStore, member: CaregiverFlow.LiveMembership
    ) async throws {
      #expect(await store.save(.diaper(.wet)))
      let local = try #require(store.events.last)
      #expect(local.by == member.join)
      try await wait { store.syncStatus(for: local.id) == .synced }
      let env = ShortcutEnvironment(
        journal: store.journal, defaults: .standard, publisher: store.publisher,
        sharing: { store })
      #expect(await env.commitVerified(.bottle(amount: nil)) == .saved)
      let bottle = try #require(store.events.last)
      #expect(bottle.id != local.id && bottle.by == member.join)
      try await wait { store.syncStatus(for: bottle.id) == .synced }
    }
  }
#endif
