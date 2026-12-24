#if DEBUG
  import Core
  import Foundation
  import Testing

  // Practice code the app no longer uses. Goes with its cleanup.
  extension PracticeLiveSyncTests {
    @Test(.practiceSync)
    func restoringTimersAfterArchiveUsesTheSmallerJournal() async throws {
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
        logID: member.log, joinID: member.join, choice: .archive, summary: journal.joinSummary(),
        lines: [replacement.line])
      probe.rows = [replacement]
      _ = await live.fetch(flow: flow)
      #expect(live.entries.map(\.id) == [replacement.cursor.id])
      #expect(!projected.contains(archived.cursor.id))
    }

    @Test(.practiceSync)
    func practiceFeedStartStopAndUndoUseTheEnrolledJournal() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      let live = PracticeLiveSync { _, _ in probe }
      let flow = try await launch(
        live, scope: SyncScope(accountID: UUID(), logID: UUID()), directory: directory, probe: probe
      )
      let journal = try flow.selectedJournal()
      await live.appendPractice(.nursingStart(side: nil))
      let start = try #require(Timeline(events: live.entries).openSessions.first)
      #expect(start.by == flow.liveMembership?.join)
      await live.appendPractice(.nursingStop(startID: start.id))
      let stop = try #require(live.entries.first { $0.kind == .nursingStop(startID: start.id) })
      #expect(Timeline(events: live.entries).openSessions.isEmpty)
      await live.appendPractice(.stopUndone(stopID: stop.id))
      #expect(Timeline(events: try await journal.load()).openSessions.map(\.id) == [start.id])
      await live.stop()
      let saved = try await journal.load()
      await live.appendPractice(.nursingStart(side: nil))
      #expect(try await journal.load() == saved)
    }

    @Test(.practiceSync)
    func widgetFailureDoesNotBlockListeningOrInvalidateSavedEntry() async throws {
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
      let saved = await live.appendPractice(.diaper(.wet))
      #expect(live.ready && sawPending && saved)
      #expect(try await !flow.selectedJournal().load().isEmpty)
      await live.stop()
    }

    @Test(.practiceSync)
    func coldPushRestoresOnlyPracticeAndPublishesMergedSnapshot() async throws {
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
  }
#endif
