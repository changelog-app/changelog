#if DEBUG
  import Core
  import Foundation
  import Testing

  extension PracticeLiveSyncTests {
    /// One launch of the app in the background: nothing on screen, the store never opened.
    @MainActor
    private struct Launch {
      let flow: CaregiverFlow
      let store: QuickLogStore
      let live: PracticeLiveSync
      let time = TimeProbe()

      /// As ChangelogApp and PracticePushRuntime do for an intent and for a push.
      func save(_ action: QuickLogAction, in directory: URL) async throws -> UUID {
        let env = ShortcutEnvironment(
          journal: store.journal, defaults: .standard, publisher: .discarding,
          modeStore: DemoModeStore(applicationSupport: directory, realJournal: store.journal),
          sharing: {
            try? await flow.restoreForPush()
            store.live = live
            return store
          })
        try await QuickLogIntent(action: action).save(env: env) { .real }
        return try #require(await store.journal.load().last).id
      }

      /// In front of someone: the store is open and the log is live.
      func open() async throws {
        await store.refresh()
        try await flow.restoreForPush()
        await live.start(flow: flow, member: try #require(flow.liveMembership))
      }

      func wake() async throws {
        try await flow.restoreForPush()
        _ = await live.fetch(flow: flow)
      }
    }

    @MainActor
    private final class TimeProbe {
      private(set) var asked = 0
      private(set) var givenBack = 0
      private(set) var runOut: (@MainActor @Sendable () -> Void)?
      var refuses = false
      var onAsk: (@MainActor () -> Void)?

      func request(
        _ expired: @escaping @MainActor @Sendable () -> Void
      ) -> @MainActor () -> Void {
        asked += 1
        runOut = expired
        onAsk?()
        if refuses { expired() }
        return { self.givenBack += 1 }
      }
    }

    private func launch(
      _ member: CaregiverFlow.LiveMembership, in directory: URL, server: ListenerProbe,
      erasing: Bool = false
    ) throws -> Launch {
      let live = PracticeLiveSync { _, _ in server }
      let flow = makeFlow(live, directory: directory, user: erasing ? nil : member.user)
      let store = QuickLogStore(journal: try flow.selectedJournal(), publisher: .discarding)
      store.sharing = flow
      live.store = store
      let launch = Launch(flow: flow, store: store, live: live)
      live.uploadTime = launch.time.request
      return launch
    }

    /// What the phone's own record says after the app is gone.
    private func notSent(
      _ phone: Launch, _ member: CaregiverFlow.LiveMembership, _ server: ListenerProbe
    ) async throws -> Set<UUID> {
      try await SyncSession.live(
        journal: phone.store.journal, transport: server, scope: member.scope,
        caregiverID: member.join
      ).snapshot().pendingIDs
    }

    private func withSharedPhone(
      _ test: (CaregiverFlow.LiveMembership, URL, ListenerProbe) async throws -> Void
    ) async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let member = CaregiverFlow.LiveMembership(user: UUID(), log: UUID(), join: UUID())
        let server = ListenerProbe()
        let first = try launch(member, in: directory, server: server)
        try await enroll(first.flow, member)
        try first.flow.scope().file.write(
          CaregiverMembershipRecord(logID: member.log, joinID: member.join, completed: true))
        try await test(member, directory, server)
      }
    }

    @Test func saveOutsideTheAppUploadsInTimeFromIOS() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        var online: CheckedContinuation<Void, Never>?
        server.beforeUpload = { await withCheckedContinuation { online = $0 } }
        let id = try await phone.save(.wet, in: directory)
        // Saved and confirmed while the network still hangs.
        try await wait { online != nil }
        #expect(phone.time.asked == 1 && phone.time.givenBack == 0 && server.uploads.isEmpty)
        online?.resume()
        try await wait { phone.time.givenBack == 1 }
        #expect(server.uploads == [id])
        await phone.live.stop()
      }
    }

    @Test(arguments: [true, false])
    func entryOutOfTimeGoesUpOnceOnTheNextWake(beforeUpload: Bool) async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        phone.time.refuses = beforeUpload
        var (hanging, canceled) = (false, false)
        server.beforeUpload = {
          hanging = true
          defer { canceled = Task.isCancelled }
          try await Task.sleep(for: .seconds(60))
        }
        let id = try await phone.save(.wet, in: directory)
        if !beforeUpload {
          try await wait { hanging }
          phone.time.runOut?()
          try await wait { canceled }
        }
        try await wait { phone.time.givenBack == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(phone.time.asked == 1 && phone.time.givenBack == 1)
        #expect(server.uploads.isEmpty && hanging != beforeUpload)
        #expect(try await notSent(phone, member, server) == [id])

        server.beforeUpload = nil
        let woken = try launch(member, in: directory, server: server)
        try await woken.wake()
        #expect(server.uploads == [id])
        try await woken.wake()
        #expect(server.uploads == [id])
        #expect(try await woken.store.journal.load().map(\.id) == [id])
        await woken.live.stop()
      }
    }

    @Test func wakeUploadsWhatWasSavedOfflineButNoRunningTimer() async throws {
      try await withSharedPhone { member, directory, server in
        server.pageFailure = .offline
        let phone = try launch(member, in: directory, server: server)
        let diaper = try await phone.save(.dirty, in: directory)
        try await wait { phone.time.givenBack == 1 }
        let timer = try await phone.save(.startNursing, in: directory)
        try await wait { phone.time.givenBack == 2 }
        #expect(server.uploads.isEmpty)
        #expect(try await notSent(phone, member, server) == [diaper])
        await phone.live.stop()

        server.pageFailure = nil
        let woken = try launch(member, in: directory, server: server)
        try await woken.wake()
        #expect(server.uploads == [diaper])
        #expect(try await woken.store.journal.load().map(\.id) == [diaper, timer])
        await woken.live.stop()
      }
    }

    @Test func wakeUploadsNothingOnceSharingEndedOrAnEraseIsUnfinished() async throws {
      try await withSharedPhone { member, directory, server in
        server.pageFailure = .offline
        let phone = try launch(member, in: directory, server: server)
        _ = try await phone.save(.wet, in: directory)
        try await wait { phone.time.givenBack == 1 }
        await phone.live.stop()

        // An unfinished erase hides the account, as LiveMembershipClient does.
        server.pageFailure = nil
        let pages = server.pages
        let erasing = try launch(member, in: directory, server: server, erasing: true)
        try await erasing.wake()
        #expect(server.pages == pages && server.uploads.isEmpty)

        server.pageFailure = .unauthorized
        server.status = .success(.none)
        let ended = try launch(member, in: directory, server: server)
        try await ended.wake()
        #expect(server.uploads.isEmpty)

        // Sharing stopped on this phone: the server is back, the answer is gone.
        server.pageFailure = nil
        server.status = .success(.active)
        try await ended.store.journal.stopSharing()
        let left = try launch(member, in: directory, server: server)
        try await left.wake()
        #expect(left.flow.liveMembership == nil && server.uploads.isEmpty)
      }
    }

    /// iOS ends an app that keeps the time.
    @Test func timeIsGivenBackWhenNothingUploads() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        // Sharing ends while the save is still being confirmed.
        phone.time.onAsk = { phone.flow.eligibleMembership = nil }
        _ = try await phone.save(.wet, in: directory)
        #expect(phone.time.asked == 1 && phone.time.givenBack == 1 && server.pages == 0)
      }
    }

    @Test func leavingTheScreenHoldsTimeForWaitingEntriesOnly() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        try await phone.open()
        #expect(await phone.store.save(.nursingStart(side: .left)))
        try await wait { phone.live.diagnostics?.status == .waiting && server.callbacks != nil }
        phone.live.leaveScreen()
        #expect(phone.time.asked == 0)
        // Locked in the middle of a save: it lands after the app left.
        #expect(await phone.store.save(.diaper(.wet)))
        #expect(phone.time.asked == 1)
        try await wait { phone.time.givenBack == 1 }
        #expect(server.uploads == [try #require(phone.store.events.last).id])
        await phone.live.stop()
      }
    }

    @Test func overlappingPassesUploadOnce() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        try await phone.open()
        var online: CheckedContinuation<Void, Never>?
        server.beforeUpload = {
          guard online == nil else { return }
          await withCheckedContinuation { online = $0 }
        }
        #expect(await phone.store.save(.diaper(.wet)))
        try await wait { online != nil }
        // The open app uploads, then someone locks it, a push arrives and they come back.
        phone.live.leaveScreen()
        let push = Task { try await phone.wake() }
        try await Task.sleep(for: .milliseconds(20))
        await phone.live.start(flow: phone.flow, member: member)
        #expect(phone.time.asked == 1 && phone.time.givenBack == 0)
        online?.resume()
        try await push.value
        try await wait { phone.time.givenBack == 1 && phone.store.pendingSyncCount == 0 }
        #expect(server.uploads == [try #require(phone.store.events.last).id])
        await phone.live.stop()
      }
    }

    @Test(arguments: [true, false])
    func leavingTheScreenSendsNothingOnceStopped(erasing: Bool) async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        try await phone.open()
        var hanging = false
        server.beforeUpload = {
          hanging = true
          try await Task.sleep(for: .seconds(60))
        }
        #expect(await phone.store.save(.diaper(.wet)))
        try await wait { hanging }
        phone.live.leaveScreen()
        #expect(phone.time.asked == 1)
        // Sign-out and erase block the account, the end of sharing drops the membership. Then both
        // stop the live log.
        if erasing {
          phone.flow.disconnectingUser = member.user
        } else {
          phone.flow.eligibleMembership = nil
        }
        await phone.live.stop()
        try await wait { phone.time.givenBack == 1 }
        server.beforeUpload = nil
        #expect(await phone.store.save(.diaper(.dirty)))
        phone.live.leaveScreen()
        #expect(phone.time.asked == 1 && phone.time.givenBack == 1 && server.uploads.isEmpty)
      }
    }

    /// A push gets 23 seconds, a save its own time. One running out must not end the other.
    @Test func pushOutOfTimeLeavesTheQueuedSaveAlone() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        var stalled = false
        server.beforeMembership = {
          guard !stalled else { return }
          stalled = true
          try? await Task.sleep(for: .seconds(60))
        }
        let push = Task { try await phone.wake() }
        try await wait { stalled }
        let id = try await phone.save(.wet, in: directory)
        try await Task.sleep(for: .milliseconds(20))
        push.cancel()
        try await wait { phone.time.givenBack == 1 }
        #expect(phone.time.asked == 1 && server.uploads == [id])
        await phone.live.stop()
      }
    }

    @Test func saveOutOfTimeStopsEvenWithTheAppOpen() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        try await phone.open()
        try await wait { server.callbacks != nil && phone.live.diagnostics?.lastSync != nil }
        var (hanging, canceled) = (false, false)
        server.beforeUpload = {
          hanging = true
          defer { canceled = Task.isCancelled }
          try await Task.sleep(for: .seconds(60))
        }
        let id = try await phone.save(.wet, in: directory)
        try await wait { hanging }
        phone.time.runOut?()
        try await wait { canceled }
        server.beforeUpload = nil
        await phone.live.retry()
        try await wait { server.uploads == [id] }
        await phone.live.stop()
      }
    }

    @Test func offlineShortcutSaveCountsAsWaitingAtOnce() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        try await phone.open()
        try await wait { phone.live.diagnostics?.lastSync != nil && server.callbacks != nil }
        #expect(phone.store.aggregateSyncStatus == .synced)
        var online: CheckedContinuation<Void, Never>?
        server.beforeMembership = {
          guard online == nil else { return }
          await withCheckedContinuation { online = $0 }
        }
        server.pageFailure = .offline
        let id = try await phone.save(.wet, in: directory)
        try await wait { online != nil }
        @MainActor func isWaiting() -> Bool {
          phone.store.pendingSyncCount == 1 && phone.store.syncStatus(for: id) == .waiting
            && phone.store.aggregateSyncStatus == .waiting
        }
        #expect(isWaiting())
        online?.resume()
        try await wait { phone.time.givenBack == 1 }
        #expect(isWaiting() && server.uploads.isEmpty)
        server.pageFailure = nil
        try await phone.wake()
        #expect(server.uploads == [id] && phone.store.pendingSyncCount == 0)
        #expect(phone.store.aggregateSyncStatus == .synced)
        await phone.live.stop()
      }
    }

    @Test func phoneThatDoesNotShareAsksForNoTime() async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let member = CaregiverFlow.LiveMembership(user: UUID(), log: UUID(), join: UUID())
        let server = ListenerProbe()
        let phone = try launch(member, in: directory, server: server)
        _ = try await phone.save(.wet, in: directory)
        try await phone.wake()
        #expect(phone.time.asked == 0 && server.pages == 0 && server.uploads.isEmpty)
      }
    }
  }
#endif
