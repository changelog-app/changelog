#if DEBUG
  import Core
  import Foundation
  import Testing

  extension CaregiverFlowTests {
    enum WidgetBindingCase: CaseIterable {
      case owner, completed, otherUser, otherLog, otherJoin, pending, ended, unreadable
      case noUser, signedOut, disconnecting, accountChanged, serverAnswer, demo
    }

    @Test(arguments: WidgetBindingCase.allCases)
    func busyLaunchKeepsOnlyMatchingWidgetBinding(scenario: WidgetBindingCase) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let user = UUID()
      let hub = InMemoryMembershipHub()
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in })
      let flow = CaregiverFlow(
        account: account, client: hub.endpoint(userID: scenario == .noUser ? nil : user),
        directory: directory, project: "test",
        realJournal: Journal(url: directory.appending(path: "private/events.jsonl")),
        recoveryKey: { marker, _, _ in marker })
      let file = CaregiverMembershipFile(directory: directory, project: "test", userID: user)
      let cached = CaregiverMembershipRecord(
        logID: UUID(), joinID: UUID(), completed: scenario == .completed,
        wasOwner: scenario != .pending && scenario != .completed)
      try file.write(cached)
      let member = CareWidgetFile.Member(
        user: scenario == .otherUser ? UUID() : user,
        log: scenario == .otherLog ? UUID() : cached.logID,
        join: scenario == .otherJoin ? UUID() : cached.joinID)
      if scenario == .demo {
        try CareWidgetFile.select(.practice, in: directory, reload: {})
      } else {
        _ = try CareWidgetFile.selectMember(
          member, practice: false, in: directory, normalLaunch: true)
      }
      try await checkWidgetBinding(
        flow, scenario: scenario, directory: directory, member: member, file: file)
    }

    private func checkWidgetBinding(
      _ flow: CaregiverFlow, scenario: WidgetBindingCase, directory: URL,
      member: CareWidgetFile.Member, file: CaregiverMembershipFile
    ) async throws {
      if scenario == .ended { try file.markEnded() }
      if scenario == .unreadable { try Data("invalid".utf8).write(to: file.url) }
      if scenario == .signedOut { try await flow.account.signOut() }
      if scenario == .disconnecting { flow.disconnectingUser = flow.currentUser }
      if scenario == .accountChanged { flow.recordedUser = UUID() }
      if scenario == .serverAnswer { flow.record = try file.read() }
      await flow.run("Unexpected widget test failure") {
        #expect(flow.busy)
        try await flow.restoreForPush()
        #expect(flow.liveMembership == nil)
        _ = try flow.selectWidgetWithoutLiveMembership(
          in: directory, normalLaunch: scenario != .demo)
        let selection = try CareWidgetFile.selection(in: directory)
        #expect(selection?.member == (scenario == .owner || scenario == .completed ? member : nil))
        #expect(selection?.mode == (scenario == .demo ? .practice : .real))
      }
      #expect(flow.message == nil)
    }

    @Test func offlineRelaunchUsesEnrollmentButNotNamesUntilRecovery() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      var failure: URLError.Code?
      var staleRoster = false
      let hub = InMemoryMembershipHub(
        checkStatus: { if let failure { throw URLError(failure) } },
        checkRoster: { if staleRoster { throw URLError(.notConnectedToInternet) } })
      let user = UUID()
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      let guest = exitFlow(user, directory: directory, hub: hub) {}
      let live = PracticeLiveSync { _, _ in nil }
      try await join(owner, guest)
      staleRoster = true
      await guest.checkMembership()
      let stale = guest.sharingStatus(live: live)
      #expect(stale.value == "Last shared with Owner · Offline")

      staleRoster = false
      failure = .notConnectedToInternet
      let relaunched = exitFlow(user, directory: directory, hub: hub) {}
      await relaunched.refresh()
      #expect(relaunched.liveMembership == guest.liveMembership)
      #expect(relaunched.sharingStatus(live: live).value == "Shared log · Offline")
      #expect(relaunched.roster == nil)

      failure = .timedOut
      await relaunched.retrySharing(live: live)
      let failed = relaunched.sharingStatus(live: live)
      #expect(failed.retry == .membership && failed.reportState == .waiting)
      failure = nil
      await relaunched.retrySharing(live: live)
      let recovered = relaunched.sharingStatus(live: live)
      #expect(recovered.value == "Shared with Owner · Waiting to sync")
      #expect(relaunched.message == nil)
    }

    @Test func failedCheckAfterCreateRetriesInsteadOfReportingOff() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      var loseReply = true
      let hub = InMemoryMembershipHub(checkStatus: {
        if loseReply { throw URLError(.networkConnectionLost) }
      })
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      let live = PracticeLiveSync { _, _ in nil }
      await owner.refresh()
      owner.startCreate()
      await owner.submit(name: "Robin")
      let status = owner.sharingStatus(live: live)
      #expect(status.retry == .membership && status.reportState == .waiting)
      #expect(owner.message != nil)
      loseReply = false
      await owner.retrySharing(live: live)
      #expect(owner.message == nil)
      #expect(owner.sharingStatus(live: live).health == "Waiting to sync")
    }

    @Test func offlineMembershipCheckOverridesAnActiveEnrollmentUntilRetry() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      var offline = false
      let hub = InMemoryMembershipHub(checkStatus: {
        if offline { throw URLError(.notConnectedToInternet) }
      })
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      let live = PracticeLiveSync { _, _ in nil }
      owner.startCreate()
      await owner.submit(name: "Robin")
      let member = try #require(owner.liveMembership)
      offline = true
      await owner.checkMembership()
      let status = owner.sharingStatus(live: live)
      #expect(owner.liveMembership == member)
      #expect(status.value == "Shared log · Offline")
      #expect(status.retry == .membership && status.reportState == .waiting)
      await owner.retrySharing(live: live)
      let retried = owner.sharingStatus(live: live)
      #expect(retried.value == status.value && retried.reportState == status.reportState)
      offline = false
      await owner.retrySharing(live: live)
      #expect(owner.sharingStatus(live: live).value == "Just you · Waiting to sync")
    }

    @Test func signingOutDuringRosterLookupHidesPreviousMembership() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      var signOut: (() async throws -> Void)?
      let hub = InMemoryMembershipHub(checkRoster: { try await signOut?() })
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      let guest = exitFlow(UUID(), directory: directory, hub: hub) {}
      let live = PracticeLiveSync { _, _ in nil }
      try await join(owner, guest)
      signOut = { [weak owner] in
        try await owner?.account.signOut()
        #expect(owner?.sharingRoster == nil)
        await owner?.refresh()
      }
      await owner.checkMembership()
      #expect(owner.roster == nil && owner.liveMembership == nil)
      #expect(owner.sharingStatus(live: live).value == "This iPhone only")
    }
  }

  extension PracticeLiveSyncTests {
    @Test(arguments: [SyncFailure.offline, .unavailable])
    func failedColdCheckReadsHistoryWithoutEnablingSync(_ failure: SyncFailure) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let transport = ListenerProbe()
      let live = PracticeLiveSync { _, _ in transport }
      let user = UUID()
      let owner = makeFlow(live, directory: directory, user: user)
      owner.startCreate()
      await owner.submit(name: "Robin")
      let member = try #require(owner.liveMembership)
      _ = await live.fetch(flow: owner)
      #expect(live.diagnostics?.lastSync != nil)
      let journal = try owner.selectedJournal()
      try await journal.append(CareEvent(kind: .diaper(.wet), by: member.join))
      await live.stop()

      let relaunched = makeFlow(live, directory: directory, user: user)
      await relaunched.runMembershipCheck {
        _ = try relaunched.scope()
        throw failure
      }
      let status = relaunched.sharingStatus(live: live)
      #expect(relaunched.liveMembership == nil && !live.ready)
      #expect(relaunched.record == nil && relaunched.roster == nil)
      #expect(status.relationship == "Shared log" && status.showsOfflineIcon)
      #expect(status.lastSuccess != nil && status.lastSuccess != "Never")
      #expect(status.details.contains("1 entry waiting"))
      #expect(status.reportState == .waiting && status.retry == .membership)

      relaunched.record = CaregiverMembershipRecord(
        logID: member.log, joinID: UUID(), completed: true)
      #expect(relaunched.sharingStatus(live: live).lastSuccess == nil)
    }

    @Test func localReadFailureKeepsKnownHistory() {
      var history = PracticeLiveSync.SharingHistory()
      history.recordLocalFailure()
      #expect(!history.known && history.diagnostics?.status == .failed)
      let lastSync = Date(timeIntervalSince1970: 12)
      history.recordLocalFailure(SyncDiagnostics(lastSync: lastSync, pendingCount: 2))
      history.recordLocalFailure()
      #expect(history.known && history.diagnostics?.status == .failed)
      #expect(history.diagnostics?.lastSync == lastSync && history.diagnostics?.pendingCount == 2)
    }

    @Test func onlyPassOutageShowsTopIconWhenSocketFails() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      probe.listenFailure = .unavailable
      let live = PracticeLiveSync { _, _ in probe }
      let owner = makeFlow(live, directory: directory, user: UUID())
      owner.startCreate()
      await owner.submit(name: "Robin")
      let member = try #require(owner.liveMembership)
      await live.start(flow: owner, member: member)
      try await wait {
        live.diagnostics?.lastSync != nil && live.diagnostics?.lastErrorCode == "unavailable"
      }
      #expect(!owner.sharingStatus(live: live).showsOfflineIcon)

      probe.pageFailure = .offline
      await live.retry()
      try await wait { owner.sharingStatus(live: live).showsOfflineIcon }
      probe.pageFailure = nil
      await live.retry()
      try await wait {
        !owner.sharingStatus(live: live).showsOfflineIcon
          && live.diagnostics?.lastErrorCode == "unavailable"
      }
      await live.stop()
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .cannotConnectToHost, .timedOut])
    func goodPassRechecksFailedMembershipOnce(_ code: URLError.Code) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      var (down, failed, confirmed) = (false, 0, 0)
      let hub = InMemoryMembershipHub(
        checkStatus: {
          guard down else { return }
          failed += 1
          throw URLError(code)
        }, checkRoster: { confirmed += 1 })
      let probe = ListenerProbe()
      let live = PracticeLiveSync { _, _ in probe }
      let owner = makeFlow(live, directory: directory, user: UUID(), hub: hub)
      owner.startCreate()
      await owner.submit(name: "Robin")
      let member = try #require(owner.liveMembership)
      down = true
      await owner.checkMembership()
      (failed, confirmed) = (0, 0)
      await live.start(flow: owner, member: member)
      try await wait { failed == 1 && probe.callbacks != nil }
      // Entries sync again before the membership check does. It waits for the next pass.
      try await Task.sleep(for: .milliseconds(50))
      let expected =
        code == .notConnectedToInternet ? "Shared log · Offline" : "Shared log · Couldn’t sync"
      #expect(failed == 1 && owner.sharingStatus(live: live).value == expected)
      down = false
      let callbacks = try #require(probe.callbacks)
      try await callbacks.subscribed(member.scope)
      try await wait { owner.sharingStatus(live: live).reportState == .synced }
      #expect(owner.membershipFailure == nil && owner.liveMembership == member)
      let pages = probe.pages
      try await callbacks.insert(member.scope)
      try await wait { probe.pages > pages }
      try await Task.sleep(for: .milliseconds(50))
      #expect(failed == 1 && confirmed == 1)
      await live.stop()
    }
  }
#endif
