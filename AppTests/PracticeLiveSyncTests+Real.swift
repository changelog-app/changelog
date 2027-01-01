#if DEBUG
  import Core
  import Foundation
  import Synchronization
  import Testing

  extension PracticeLiveSyncTests {
    @Test func coldRealFetchReprojectsAfterArchiveWithoutAListener() async throws {
      let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      probe.rows = [try remoteDiaper()]
      let live = PracticeLiveSync { _, _ in probe }
      let flow = makeFlow(live, directory: directory, user: UUID())
      let journal = flow.selectedJournal()
      let scope = try flow.scope()
      let record = CaregiverMembershipRecord(logID: UUID(), joinID: UUID(), completed: true)
      let member = flow.binding(scope, record)
      let feed = CareEvent(kind: .nursingStart(side: .left))
      try await journal.append(feed)
      try await journal.append(CareEvent(kind: .diaper(.wet)))
      let snapshots = Mutex<[WidgetSnapshot]>([])
      let publisher = SnapshotPublisher(
        write: { snapshot in snapshots.withLock { $0.append(snapshot) } }, reload: {})
      let store = QuickLogStore(journal: journal, publisher: publisher)
      live.store = store
      await store.refresh()
      await publisher.finishPublication()
      try #require(store.events.count == 2 && store.summary?.openNursing != nil)
      snapshots.withLock { $0.removeAll() }
      try await journal.finishJoin(
        logID: member.log, joinID: member.join, choice: .archive, summary: journal.joinSummary(),
        arrived: .init(), scope: member.scope)
      try scope.file.write(record)
      try await flow.restoreForPush()
      #expect(await live.fetch(flow: flow) == .newData)
      #expect(await live.fetch(flow: flow) == .noData)
      let remoteID = try #require(probe.rows.first?.cursor.id)
      // Archive leaves a running timer alone.
      #expect(store.entries.map(\.id) == [feed.id, remoteID])
      let writes = snapshots.withLock { $0 }
      #expect(writes.count == 1)
      let snapshot = try #require(writes.first)
      #expect(snapshot.lastDiaperKind == .dirty && snapshot.runningFeedStart == feed.date)
      #expect(probe.callbacks == nil)
      await live.stop()
    }

    @Test func realMergeProjectsOnceAndLocalWritesWakeTheSameSession() async throws {
      let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let member = CaregiverFlow.LiveMembership(user: UUID(), log: UUID(), join: UUID())
      let probe = ListenerProbe()
      let live = PracticeLiveSync { _, _ in probe }
      let flow = makeFlow(live, directory: directory, user: member.user)
      let journal = flow.selectedJournal()
      try await enroll(flow, member)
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
      let other = SyncScope(accountID: member.user, logID: UUID())
      await #expect(throws: CancellationError.self) { try await callbacks.insert(other) }
      try await callbacks.insert(member.scope)
      try await callbacks.insert(member.scope)
      try await wait { store.entries.map(\.id) == [row.cursor.id] }
      await publisher.finishPublication()
      #expect(store.entries.map(\.id) == [row.cursor.id])
      #expect(snapshots.withLock { $0.map(\.lastDiaperKind) } == [.dirty])
      try await checkLocalSaves(store, member: member, directory: directory)
      await live.stop()
    }

    @Test(arguments: [true, false])
    func coldTimerStopUploadsOnlyFromAnEnrolledPhone(enrolled: Bool) async throws {
      let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      var connections = 0
      let probe = ListenerProbe()
      let live = PracticeLiveSync(makeTransport: { _, _ in
        connections += 1
        return probe
      })
      let flow = makeFlow(live, directory: directory, user: UUID())
      let journal = flow.selectedJournal()
      let scope = try flow.scope()
      let record = CaregiverMembershipRecord(logID: UUID(), joinID: UUID(), completed: true)
      if enrolled {
        try await enroll(flow, flow.binding(scope, record))
        try scope.file.write(record)
      }
      let author = enrolled ? record.joinID : nil
      let feed = CareEvent(kind: .nursingStart(side: .left), by: author)
      try await journal.append(feed)
      // Never opened, like the store behind a Lock Screen tap that launches the app.
      let store = QuickLogStore(journal: journal, publisher: .disabled)
      live.store = store
      let env = ShortcutEnvironment(
        journal: journal, defaults: .standard, publisher: .disabled,
        modeStore: DemoModeStore(applicationSupport: directory, realJournal: journal),
        sharing: {
          try? await flow.restoreForPush()
          store.sharing = flow
          store.live = live
          return store
        })
      let id = feed.id.uuidString.lowercased()
      let outcome = await env.timerAction(
        .stop, attributes: FeedTimerAttributes(sessionID: id, byID: id), local: store,
        enabled: { true }, switched: {})
      #expect(outcome == .saved)
      let stop = try #require(try await journal.load().last)
      #expect(stop.kind == .nursingStop(startID: feed.id) && stop.by == author)
      if enrolled { try await wait { store.syncStatus(for: feed.id) == .synced } }
      #expect(connections == (enrolled ? 1 : 0))
      await live.stop()
    }

    @Test func widgetFailureNeitherBlocksListeningNorLosesTheEntry() async throws {
      try await withSharedPhone { member, directory, server in
        var tries = 0
        let phone = try launch(
          member, in: directory, server: server,
          publishKnown: { _, _ in
            tries += 1
            throw CocoaError(.fileWriteNoPermission)
          })
        try await phone.open()
        #expect(await phone.store.save(.diaper(.wet)))
        let id = try #require(phone.store.events.last).id
        try await wait { server.callbacks != nil && server.uploads == [id] && tries > 1 }
        #expect(phone.live.ready && phone.store.syncStatus(for: id) == .synced)
        #expect(try await phone.store.journal.load().map(\.id) == [id])
        await phone.live.stop()
      }
    }

    @Test func coldPushNeedsAFinishedJoinAndSharingThatStillRuns() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        let file = try phone.flow.scope().file
        let finished = try #require(try file.read())
        try file.write(CaregiverMembershipRecord(logID: member.log, joinID: member.join))
        try await phone.flow.restoreForPush()
        #expect(await phone.live.fetch(flow: phone.flow) == .noData && server.pages == 0)

        try file.write(finished)
        let remote = try remoteDiaper()
        server.rows = [remote]
        try await phone.flow.restoreForPush()
        #expect(await phone.live.fetch(flow: phone.flow) == .newData)
        #expect(await phone.live.fetch(flow: phone.flow) == .noData)
        #expect(server.after == remote.cursor)
        server.status = .success(.none)
        #expect(await phone.live.fetch(flow: phone.flow) == .noData)
        #expect(phone.flow.sharingEnded && !phone.live.ready)
        #expect(try file.hasEnded() && file.read() == nil)
        #expect(try await phone.store.journal.load().map(\.id) == [remote.cursor.id])

        let pages = server.pages
        try await phone.flow.account.signOut()
        try await phone.flow.restoreForPush()
        #expect(await phone.live.fetch(flow: phone.flow) == .noData && server.pages == pages)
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
      try await checkTimerActions(store, member: member)
    }

    // Sharing must not disable Stop and Switch side on the Lock Screen.
    private func checkTimerActions(
      _ store: QuickLogStore, member: CaregiverFlow.LiveMembership
    ) async throws {
      #expect(await store.save(.nursingStart(side: .left)))
      let start = try #require(store.events.last)
      let id = start.id.uuidString.lowercased()
      let steps: [(FeedTimerAction, CareEvent.Kind)] = [
        (.switchSide, .nursingSwitch(startID: start.id, side: .right)),
        (.stop, .nursingStop(startID: start.id)),
      ]
      for (action, kind) in steps {
        let outcome = await store.performTimerAction(
          action, attributes: FeedTimerAttributes(sessionID: id, byID: id), enabled: { true },
          switched: {})
        #expect(outcome == .saved)
        let saved = try #require(store.events.last)
        #expect(saved.kind == kind && saved.by == member.join)
      }
      try await wait { store.syncStatus(for: start.id) == .synced && store.pendingSyncCount == 0 }
    }
  }
#endif
