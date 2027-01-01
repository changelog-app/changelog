#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  extension RealStore: PracticeListeningTransport {
    func listen(
      onSubscribed: @escaping @Sendable (SyncScope) async throws -> Void,
      onInsert: @escaping @Sendable (SyncScope) async throws -> Void
    ) async throws {
      for await _ in AsyncStream<Void>(unfolding: { try? await Task.sleep(for: .seconds(60)) }) {}
    }
  }

  /// The app and its widget share a folder. The partner's phone saves through its own widget.
  extension PracticeLiveSyncTests {
    @MainActor
    struct WidgetHome {
      let member: CaregiverFlow.LiveMembership
      let directory: URL
      var container: URL { directory.appending(path: "Group") }
      var saved: CareWidgetFile.Member {
        .init(user: member.user, log: member.log, join: member.join)
      }

      var publisher: SnapshotPublisher {
        let container = container
        return SnapshotPublisher(
          write: { try CareWidgetFile.write($0, in: container) },
          writePhone: { try CareWidgetFile.write($0, in: container) }, reload: {},
          preferences: { .init(interval: 180, mode: nil, lastFixed: nil, volumeUnit: .fluidOunces) }
        )
      }

      var isShared: Bool {
        let phone = try? CareWidgetFile.phone(in: container)
        let known = try? CareWidgetFile.known(for: saved, in: container)
        return known?.shared != nil && known?.shared == phone?.revision
      }

      func drawn(_ server: RealStore, answers: Bool = true) async throws -> WidgetSnapshot {
        let (container, saved, generation) = (container, saved, UUID())
        let access = WidgetCredentials.Access(
          device: UUID(), user: member.user, log: member.log, join: member.join,
          endpoint: try #require(URL(string: "https://example.invalid")), key: Data(), real: true)
        let sources = CareWidgetProvider.Sources(
          projection: { .real(generation: generation) },
          selection: { .init(mode: .real, member: saved) }, access: { access },
          known: { try CareWidgetFile.known(for: $0, in: container) },
          phone: { try CareWidgetFile.phone(in: container) },
          fetch: { _ in
            guard answers else { throw URLError(.notConnectedToInternet) }
            return await server.widget()
          })
        let provider = CareWidgetProvider(sources: sources) {
          try CareWidgetFile.read(in: container)
        }
        return try #require(await provider.refreshedEntry(isPreview: false).content.snapshot)
      }
    }

    private func home(
      _ log: UUID, in directory: URL, server: RealStore
    ) async throws -> (home: WidgetHome, start: @MainActor () throws -> Launch) {
      let member = CaregiverFlow.LiveMembership(user: UUID(), log: log, join: UUID())
      let home = WidgetHome(member: member, directory: directory.appending(path: "\(member.user)"))
      let start = { @MainActor in
        try launch(
          member, in: home.directory, server: server, publisher: home.publisher,
          publishKnown: { known, _ in
            try CareWidgetFile.writeKnown(
              .init(
                member: home.saved, upload: known.upload, shared: known.shared,
                hasGap: known.hasGap),
              in: home.container)
          })
      }
      let first = try start()
      try await enroll(first.flow, member)
      try first.flow.scope().file.write(
        CaregiverMembershipRecord(logID: log, joinID: member.join, completed: true))
      return (home, start)
    }

    private func saveFromWidget(
      _ action: QuickLogAction, on phone: Launch, in directory: URL
    ) async throws {
      let (completed, finish) = AsyncStream<Void>.makeStream()
      phone.time.onReturn = { finish.finish() }
      defer { phone.time.onReturn = nil }
      _ = try await phone.save(action, in: directory)
      try #require(phone.time.asked == 1, "Widget save did not request upload time")
      for await _ in completed {}
      try #require(phone.time.givenBack == 1, "Widget save did not return upload time")
    }

    /// iOS ends the partner's app right after the server has the request.
    private func partnerSaves(_ log: UUID, in directory: URL, server: RealStore) async throws {
      let (partner, start) = try await home(log, in: directory, server: server)
      await server.afterUpload { [server] in
        await server.failBoxes(true)
        throw SyncFailure.unavailable
      }
      let phone = try start()
      try await saveFromWidget(.wet, on: phone, in: partner.directory)
      await phone.live.stop()
      await server.failBoxes(false)
    }

    enum Loss: CaseIterable { case nothing, snapshot, unsent }

    @Test(.timeLimit(.minutes(2)), arguments: Loss.allCases)
    func closedAppsWidgetShowsThePartnersWidgetSave(_ loss: Loss) async throws {
      let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let (log, server) = (UUID(), RealStore())
      let (mine, start) = try await home(log, in: directory, server: server)
      let phone = try start()
      try await phone.open()
      let bottle = Volume(value: 90, unit: .milliliters)
      let savedBottle = await phone.store.save(.bottle(amount: bottle))
      try #require(savedBottle)
      _ = await phone.live.fetch(flow: phone.flow)
      try #require(mine.isShared, "Bottle snapshot not acknowledged after sync")
      await server.disconnect(loss == .unsent)
      if loss == .unsent {
        #expect(await phone.store.save(.diaper(.dirty)))
        await phone.store.publisher.finishPublication()
        #expect(!mine.isShared)
      }
      await phone.live.stop()
      await server.disconnect(false)

      if loss == .nothing {
        // Its own widget starts a timer. That is on no other phone, and nothing waits for it.
        let closed = try start()
        try await saveFromWidget(.startNursing, on: closed, in: mine.directory)
        await closed.live.stop()
        #expect(mine.isShared)
      }
      try await partnerSaves(log, in: directory, server: server)
      if loss == .snapshot {
        let folder = mine.container.appending(path: "Library/Application Support/WidgetSnapshot")
        try FileManager.default.removeItem(at: folder.appending(path: "snapshot.json"))
      }
      let shown = try await mine.drawn(server)
      #expect(shown.volumeUnit == .fluidOunces)
      // Its own unsent diaper is in no box, so this phone shows what it has, without a total.
      guard loss != .unsent else {
        return #expect(shown.totals(now: .now) == nil && shown.marks?.count == 2)
      }

      let woken = try start()
      try await woken.wake()
      await woken.store.publisher.finishPublication()
      let opened = try #require(try CareWidgetFile.read(in: mine.container))
      let totals = shown.totals(now: .now)
      #expect(totals?.wet == 1 && totals?.bottleTotal == 90)
      #expect((shown.runningFeedStart != nil) == (loss == .nothing))
      #expect(same(shown, opened))
      await woken.live.stop()
    }

    /// This phone's position is past an upload it couldn't open. Its own entries are no total.
    @Test(.timeLimit(.minutes(2)), arguments: [true, false])
    func totalsHideAfterAGap(answers: Bool) async throws {
      let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let server = RealStore()
      let (mine, start) = try await home(UUID(), in: directory, server: server)
      let phone = try start()
      try await phone.open()
      let bottle = Volume(value: 90, unit: .milliliters)
      #expect(await phone.store.save(.bottle(amount: bottle)))
      _ = await phone.live.fetch(flow: phone.flow)
      #expect(try await mine.drawn(server, answers: answers).totals(now: .now) != nil)

      await server.add(nil)
      _ = await phone.live.fetch(flow: phone.flow)
      #expect(await phone.store.save(.nursingStart(side: .left)))
      await phone.store.publisher.finishPublication()
      await phone.live.stop()
      let shown = try await mine.drawn(server, answers: answers)
      #expect(shown.totals(now: .now) == nil)
      #expect(shown.marks?.count == 1 && shown.runningFeedStart != nil)
    }

    private func same(_ shown: WidgetSnapshot, _ opened: WidgetSnapshot) -> Bool {
      shown.totals(now: .now) == opened.totals(now: .now) && shown.marks == opened.marks
        && shown.runningFeedStart == opened.runningFeedStart && shown.lastFeed == opened.lastFeed
        && shown.nextFeedAround == opened.nextFeedAround && shown.lastDiaper == opened.lastDiaper
        && shown.lastDiaperKind == opened.lastDiaperKind
    }
  }
#endif
