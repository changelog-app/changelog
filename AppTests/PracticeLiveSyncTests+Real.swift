#if DEBUG
  import Core
  import Foundation
  import Synchronization
  import Testing

  extension PracticeLiveSyncTests {
    @Test func coldRealFetchReprojectsAfterArchiveWithoutAListener() async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let probe = ListenerProbe()
        probe.rows = [try remoteDiaper()]
        var timerEvents: [[UUID]] = []
        let live = PracticeLiveSync(
          reconcileTimers: { events, _, _ in timerEvents.append(events.map(\.id)) },
          makeTransport: { _, _ in probe })
        let flow = makeFlow(live, directory: directory, user: UUID())
        let journal = try flow.selectedJournal()
        let scope = try flow.scope()
        let record = CaregiverMembershipRecord(logID: UUID(), joinID: UUID(), completed: true)
        let member = flow.binding(scope, record)
        try await journal.append(CareEvent(kind: .pumpStart))
        try await journal.append(CareEvent(kind: .diaper(.wet)))
        let snapshots = Mutex<[WidgetSnapshot]>([])
        let publisher = SnapshotPublisher(
          write: { snapshot in snapshots.withLock { $0.append(snapshot) } }, reload: {})
        let store = QuickLogStore(journal: journal, publisher: publisher)
        live.store = store
        await store.refresh()
        await publisher.finishPublication()
        try #require(store.events.count == 2 && store.summary?.openPump != nil)
        snapshots.withLock { $0.removeAll() }
        try await journal.finishJoin(
          logID: member.log, joinID: member.join, choice: .archive, summary: journal.joinSummary(),
          lines: [], scope: member.scope)
        try scope.file.write(record)
        try await flow.restoreForPush()
        #expect(await live.fetch(flow: flow) == .newData)
        #expect(await live.fetch(flow: flow) == .noData)
        let remoteID = try #require(probe.rows.first?.cursor.id)
        #expect(store.entries.map(\.id) == [remoteID])
        #expect(store.summary?.openPump == nil)
        let writes = snapshots.withLock { $0 }
        #expect(writes.count == 1)
        let snapshot = try #require(writes.first)
        #expect(snapshot.lastDiaperKind == .dirty && snapshot.runningPumpStart == nil)
        #expect(timerEvents == [[remoteID]])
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
        probe.rows = [row]
        let practice = SyncScope(accountID: member.user, logID: member.log)
        await #expect(throws: CancellationError.self) { try await callbacks.insert(practice, row) }
        try await callbacks.insert(member.scope, row)
        try await callbacks.insert(member.scope, row)
        try await wait { store.entries.map(\.id) == [row.cursor.id] }
        await publisher.finishPublication()
        #expect(store.entries.map(\.id) == [row.cursor.id])
        #expect(projections == 1)
        #expect(snapshots.withLock { $0.map(\.lastDiaperKind) } == [.dirty])
        #expect(await live.addPracticeEntry() == nil)
        try await checkLocalSaves(store, member: member, directory: directory)
        await live.stop()
      }
    }

    private func remoteDiaper() throws -> SyncRow {
      let remote = CareEvent(kind: .diaper(.dirty), by: UUID())
      let line = try #require(String(data: try JSONEncoder().encode(remote), encoding: .utf8))
      return SyncRow(cursor: SyncCursor(createdAt: .now, id: remote.id), line: line)
    }

    private func checkLocalSaves(
      _ store: QuickLogStore, member: CaregiverFlow.LiveMembership, directory: URL
    ) async throws {
      #expect(await store.save(.diaper(.wet)))
      let local = try #require(store.events.last)
      #expect(local.by == member.join)
      try await wait { store.syncStatus(for: local.id) == .synced }
      let env = ShortcutEnvironment(
        journal: store.journal, defaults: .standard, publisher: store.publisher,
        modeStore: DemoModeStore(applicationSupport: directory, realJournal: store.journal),
        sharing: { store })
      let access = try await env.realAccess()
      #expect(try await env.commitVerified(.bottle(amount: nil), access: access) == .saved)
      let bottle = try #require(store.events.last)
      #expect(bottle.id != local.id && bottle.by == member.join)
      try await wait { store.syncStatus(for: bottle.id) == .synced }
      try await QuickLogIntent(action: .dirty).save(env: env) { .real }
      let diaper = try #require(store.events.last)
      #expect(diaper.kind == .diaper(.dirty) && diaper.by == member.join)
      try await wait { store.syncStatus(for: diaper.id) == .synced }

      // A running timer isn't waiting to sync. Once stopped, it's one entry.
      #expect(await store.save(.nursingStart(side: .left)))
      let start = try #require(store.events.last)
      #expect(store.syncStatus(for: start.id) == nil && store.pendingSyncCount == 0)
      try await wait { store.syncState?.pendingIDs.isEmpty == true }
      #expect(store.syncState?.status(for: start.id) == .waiting)
      #expect(await store.save(.nursingStop(startID: start.id)))
      #expect(store.pendingSyncCount == 1)
      try await wait { store.syncStatus(for: start.id) == .synced && store.pendingSyncCount == 0 }
    }
  }
#endif
