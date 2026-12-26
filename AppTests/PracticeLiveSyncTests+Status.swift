#if DEBUG
  import Core
  import Foundation
  import Testing

  /// "Couldn't sync" means that entries don't get through, and nothing else (#744).
  extension PracticeLiveSyncTests {
    /// What Today and Timeline show, and the pauses the two loops ask for.
    @MainActor
    private final class Screen {
      let flow: CaregiverFlow
      let store: QuickLogStore
      let live: PracticeLiveSync
      private(set) var pauses: [Double] = []
      /// The regular looks start 10 s after the last pass began.
      var looks: [Double] { pauses.filter { $0 > 9 && $0 <= 10 } }
      var retries: [Double] { pauses.filter { $0 <= 9 || $0 > 10 } }
      var holdsLooks = false
      /// The last pass is over, and no look starts another.
      private(set) var isQuiet = false

      init(_ flow: CaregiverFlow, _ store: QuickLogStore, _ live: PracticeLiveSync) {
        (self.flow, self.store, self.live) = (flow, store, live)
        live.pause = { [weak self] seconds in
          self?.pauses.append(seconds)
          let isLook = seconds > 9 && seconds <= 10
          let holds = isLook && self?.holdsLooks == true
          if holds { self?.isQuiet = true }
          try await Task.sleep(for: holds ? .seconds(60) : .milliseconds(5))
        }
      }

      var status: SharingStatus { flow.sharingStatus(live: live) }
      var error: String? { live.diagnostics?.lastErrorCode }
      var says: String {
        if status.showsOfflineIcon { return "offline" }
        let failed = status.reportState == .failed && status.retry != nil
        return failed || store.aggregateSyncStatus == .failed || store.catchUpFailed ? "failed" : ""
      }
    }

    private func withOpenPhone(
      hub: InMemoryMembershipHub = InMemoryMembershipHub(),
      _ prepare: (ListenerProbe) -> Void, _ test: (Screen, ListenerProbe) async throws -> Void
    ) async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = ListenerProbe()
        let live = PracticeLiveSync { _, _ in server }
        let flow = makeFlow(live, directory: directory, user: UUID(), hub: hub)
        let store = QuickLogStore(journal: try flow.selectedJournal(), publisher: .discarding)
        let screen = Screen(flow, store, live)
        live.store = store
        await store.refresh()
        flow.startCreate()
        await flow.submit(name: "Robin")
        let member = try #require(flow.liveMembership)
        server.scope = member.scope
        prepare(server)
        await live.start(flow: flow, member: member)
        try await wait { live.diagnostics?.lastSync != nil }
        try await test(screen, server)
        await live.stop()
      }
    }

    @Test(arguments: [SyncFailure.unavailable, .authentication, .invalidResponse, .offline])
    func droppedLiveConnectionAloneSaysNothing(_ failure: SyncFailure) async throws {
      try await withOpenPhone(
        { $0.listenFailure = failure },
        { screen, server in
          let pages = server.pages
          try await wait { server.pages > pages + 3 }
          #expect(screen.says.isEmpty && screen.error == nil)
          #expect(screen.status.reportState == .synced)

          // A pass that fails still speaks, until the next good one.
          server.pageFailure = .invalidResponse
          try await wait { screen.says == "failed" }
          server.pageFailure = .offline
          try await wait { screen.says == "offline" }
          server.pageFailure = nil
          try await wait { screen.says.isEmpty && screen.error == nil }
        })
    }

    @Test func entriesComeInWithoutALiveConnection() async throws {
      try await withOpenPhone(
        { _ in },
        { screen, server in
          // It never opened, so nobody rings.
          let partner = try row()
          server.rows = [partner]
          try await wait { screen.store.entries.map(\.id) == [partner.cursor.id] }
          #expect(screen.retries.isEmpty)
          // A slow pass doesn't push the next one back.
          server.beforeMembership = { try? await Task.sleep(for: .milliseconds(300)) }
          try await wait { screen.looks.last.map { $0 < 9.75 } == true }
          server.beforeMembership = nil
          // Connected: a ring is enough, and no pass asks for another look.
          try await #require(server.callbacks).subscribed(#require(server.scope))
          try await ring(server)
          let asked = screen.pauses.count
          for _ in 0..<3 { try await ring(server) }
          #expect(screen.pauses.count == asked)
        })
    }

    @Test(arguments: [true, false])
    func reconnectStartsOverOnceItWasConnected(connects: Bool) async throws {
      func prepare(_ server: ListenerProbe) {
        server.dropsOnceConnected = connects
        server.listenFailure = connects ? nil : .unavailable
      }
      try await withOpenPhone(prepare) { screen, server in
        screen.holdsLooks = true
        try await wait { connects || screen.isQuiet }
        let (pages, before) = (server.pages, screen.retries.count)
        try await wait { screen.retries.count >= max(8, before + 3) }
        #expect(
          Array(screen.retries.prefix(8))
            == (connects ? Array(repeating: 1, count: 8) : [1, 2, 4, 8, 16, 32, 60, 60]))
        // A failed attempt says nothing new.
        #expect(connects || server.pages == pages)
      }
    }

    @Test func dropLooksAtOnce() async throws {
      try await withOpenPhone(
        { _ in },
        { screen, server in
          try await #require(server.callbacks).subscribed(#require(server.scope))
          try await ring(server)
          try await Task.sleep(for: .milliseconds(200))
          // From here on nothing else starts a pass.
          screen.holdsLooks = true
          server.listenFailure = .unavailable
          let pages = server.pages
          let drop = try #require(server.drop)
          drop()
          try await wait { server.pages > pages }
          #expect(screen.says.isEmpty)
        })
    }

    @Test(arguments: [true, false], [SyncFailure.invalidResponse, .unauthorized])
    func failedPassesRetrySlowerButStillLookInTime(
      connected: Bool, failure: SyncFailure
    ) async throws {
      try await withOpenPhone(
        { _ in },
        { screen, server in
          if connected { try await #require(server.callbacks).subscribed(#require(server.scope)) }
          try await ring(server)
          let before = screen.pauses.count
          server.pageFailure = failure
          try await #require(server.callbacks).insert(#require(server.scope))
          try await wait { screen.pauses.count >= before + 9 && screen.says == "failed" }
          let asked = screen.pauses.dropFirst(before).filter { $0 < 9 || $0 > 10 || !connected }
          if connected {
            #expect(Array(asked.prefix(8)) == [1, 2, 4, 8, 16, 32, 60, 60])
          } else {
            #expect(asked.allSatisfy { $0 <= 10 } && [1, 2, 4, 8].allSatisfy(asked.contains))
          }
          server.pageFailure = nil
          try await wait { screen.says.isEmpty && screen.error == nil }
        })
    }

    @Test func summaryThatFailedIsRetriedInSilence() async throws {
      try await withOpenPhone(
        { _ in },
        { screen, server in
          try await #require(server.callbacks).subscribed(#require(server.scope))
          server.summaryFailure = .invalidResponse
          #expect(await screen.store.save(.diaper(.wet)))
          try await wait { screen.retries.count >= 3 }
          #expect(Array(screen.retries.prefix(3)) == [1, 2, 4])
          #expect(screen.says.isEmpty && screen.error == nil)
          #expect(server.uploads.count == 1 && screen.store.pendingSyncCount == 0)

          server.summaryFailure = nil
          let failed = server.summaries
          try await wait { server.summaries > failed }
          // Through: later passes have nothing left to publish.
          for _ in 0..<2 { try await ring(server) }
          #expect(server.summaries == failed + 1 && server.uploads.count == 1)
        })
    }

    /// The log has something new. Returns once a pass has looked.
    private func ring(_ server: ListenerProbe) async throws {
      let pages = server.pages
      try await #require(server.callbacks).insert(#require(server.scope))
      try await wait { server.pages > pages }
    }

    @Test func keptConflictLeavesTodayAlone() async throws {
      try await withOpenPhone(
        { _ in },
        { screen, server in
          let store = screen.store
          server.pageFailure = .offline
          #expect(await store.save(.diaper(.wet)))
          let own = try #require(store.entries.first)
          // The log has another line under that ID.
          let other = CareEvent(id: own.id, date: own.value.date, kind: .bottle(amount: nil))
          let bytes = try JSONEncoder().encode(other)
          server.rows = [
            SyncRow(
              cursor: SyncCursor(createdAt: .now, id: own.id),
              line: try #require(String(data: bytes, encoding: .utf8)))
          ]
          server.pageFailure = nil
          try await wait {
            screen.live.diagnostics?.integrityConflictCount == 1 && screen.error == nil
          }
          #expect(screen.says.isEmpty)
          let status = screen.status
          #expect(status.showsProblem && status.retry == nil && status.reportState == .failed)
          #expect(await store.save(.diaper(.dirty)))
          try await wait { server.uploads.count == 1 && store.pendingSyncCount == 0 }
          #expect(screen.says.isEmpty)

          // A real failure still speaks, and takes only its own message along.
          server.pageFailure = .invalidResponse
          try await wait { screen.says == "failed" && screen.status.retry == .pass }
          server.pageFailure = nil
          try await wait { screen.says.isEmpty && screen.error == nil }
          #expect(screen.status.showsProblem && screen.status.retry == nil)
        })
    }

    // MARK: The server refuses a pass (#752)

    enum Refused: CaseIterable { case pass, fetch }

    /// One pass of the open app, or one for a push, a widget or Siri while the app is open.
    private func refuse(_ kind: Refused, _ screen: Screen, _ server: ListenerProbe) async throws {
      try await #require(server.callbacks).subscribed(#require(server.scope))
      try await ring(server)
      // From here on nothing else starts a pass.
      try await Task.sleep(for: .milliseconds(200))
      server.pageFailure = .unauthorized
      switch kind {
      case .pass: try await ring(server)
      case .fetch: #expect(await screen.live.fetch(flow: screen.flow) == .failed)
      }
    }

    @Test(arguments: Refused.allCases)
    func refusedPassIsTriedAgainWithoutARing(_ kind: Refused) async throws {
      try await withOpenPhone(
        { _ in },
        { screen, server in
          let member = screen.flow.liveMembership
          try await refuse(kind, screen, server)
          try await wait { screen.says == "failed" }
          server.pageFailure = nil
          try await wait { screen.says.isEmpty && screen.error == nil }
          #expect(screen.flow.liveMembership == member && !screen.flow.sharingEnded)
        })
    }

    @Test(arguments: Refused.allCases)
    func refusedPassOfAnEndedLogStops(_ kind: Refused) async throws {
      let hub = InMemoryMembershipHub()
      try await withOpenPhone(
        hub: hub, { _ in },
        { screen, server in
          #expect(await screen.store.save(.diaper(.wet)))
          try await wait { server.uploads.count == 1 }
          let member = try #require(screen.flow.liveMembership)
          try await hub.endpoint(userID: member.scope.accountID).endSharing(
            logID: member.scope.logID)
          try await refuse(kind, screen, server)
          try await wait { screen.flow.sharingEnded && !screen.live.isReady(for: screen.flow) }
          let (pages, asked) = (server.pages, screen.pauses.count)
          server.pageFailure = nil
          try await Task.sleep(for: .milliseconds(200))
          #expect(server.pages == pages && screen.pauses.count == asked)
          #expect(screen.store.entries.count == 1)
        })
    }

    /// A failed question never proves that access ended.
    @Test func refusedPassSurvivesAFailedCheck() async throws {
      var fails = false
      let hub = InMemoryMembershipHub(
        checkStatus: { if fails { throw MembershipError.unavailable } })
      try await withOpenPhone(
        hub: hub, { _ in },
        { screen, server in
          let member = screen.flow.liveMembership
          fails = true
          try await refuse(.pass, screen, server)
          try await wait { screen.flow.membershipFailure != nil && !screen.says.isEmpty }
          #expect(screen.flow.liveMembership == member)
          fails = false
          server.pageFailure = nil
          try await wait { screen.flow.membershipFailure == nil && screen.says.isEmpty }
        })
    }

    @Test(arguments: [true, false])
    func slowCheckHoldsUpNoRetry(connected: Bool) async throws {
      var hangs = false
      let (gate, open) = AsyncStream<Void>.makeStream()
      let hub = InMemoryMembershipHub(checkRoster: { if hangs { for await _ in gate {} } })
      try await withOpenPhone(
        hub: hub, { _ in },
        { screen, server in
          screen.live.confirmLimit = .milliseconds(20)
          hangs = true
          if connected {
            try await refuse(.pass, screen, server)
          } else {
            // Nobody rings. The regular look finds out, and the next one still comes in time.
            server.pageFailure = .unauthorized
          }
          try await wait { screen.flow.busy }
          let (pages, asked) = (server.pages, screen.pauses.count)
          try await wait { server.pages > pages + 1 }
          #expect(screen.flow.busy)
          #expect(connected || screen.pauses.dropFirst(asked).allSatisfy { $0 <= 10 })
          open.finish()
          server.pageFailure = nil
          try await wait { screen.says.isEmpty && !screen.flow.busy }
        })
    }

    /// Each scene change starts over and cancels the start before it.
    @Test func startingOverSaysNothing() async throws {
      try await withOpenPhone(
        { _ in },
        { screen, _ in
          let member = try #require(screen.flow.liveMembership)
          for _ in 0..<20 {
            let start = Task { await screen.live.start(flow: screen.flow, member: member) }
            await Task.yield()
            start.cancel()
            await start.value
            #expect(screen.says.isEmpty && screen.error == nil)
          }
        })
    }

    @Test func closedAppNeverLooks() async throws {
      try await withOpenPhone(
        { $0.listenFailure = .unavailable },
        { screen, server in
          try await wait { !screen.looks.isEmpty }
          screen.live.suspend()
          try await Task.sleep(for: .milliseconds(100))
          let (pages, asked) = (server.pages, screen.pauses.count)
          try await Task.sleep(for: .milliseconds(200))
          #expect(server.pages == pages && screen.pauses.count == asked)
        })
    }
  }
#endif
