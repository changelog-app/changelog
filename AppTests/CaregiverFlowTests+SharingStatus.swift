#if DEBUG
  import Core
  import Foundation
  import Testing

  extension CaregiverFlowTests {
    private var offline: SharingWire.Hook { { throw URLError(.notConnectedToInternet) } }

    private func fail(_ phone: EncryptedAppPhone, _ code: URLError.Code) {
      for call in ["log_status", "my_log_by_nonce", "log_people"] {
        phone.wire.before[call] = { throw URLError(code) }
      }
    }

    @Test func offlineRelaunchUsesEnrollmentButNotNamesUntilRecovery() async throws {
      let (_, guest) = try await pair()
      let member = guest.member
      guest.wire.before["log_people"] = offline
      await guest.flow.checkMembership()
      #expect(
        guest.flow.sharingStatus(live: guest.live).value == "Last shared with Robin · Offline")

      fail(guest, .notConnectedToInternet)
      guest.launch()
      await guest.flow.refresh()
      #expect(guest.member == member && guest.flow.roster == nil)
      #expect(guest.flow.sharingStatus(live: guest.live).value == "Shared log · Offline")

      fail(guest, .timedOut)
      await guest.flow.retrySharing(live: guest.live)
      let failed = guest.flow.sharingStatus(live: guest.live)
      #expect(failed.retry == .membership && failed.reportState == .waiting)
      guest.wire.before = [:]
      await guest.flow.retrySharing(live: guest.live)
      let recovered = guest.flow.sharingStatus(live: guest.live).value
      #expect(recovered == "Shared with Robin · Waiting to sync")
      #expect(guest.flow.message == nil)
    }

    @Test func offlineCheckOverridesAnActiveEnrollmentUntilRetry() async throws {
      let owner = EncryptedAppPhone(server)
      await owner.create()
      let member = try #require(owner.member)
      fail(owner, .notConnectedToInternet)
      await owner.flow.checkMembership()
      for _ in 1...2 {
        let status = owner.flow.sharingStatus(live: owner.live)
        #expect(owner.member == member && status.value == "Shared log · Offline")
        #expect(status.retry == .membership && status.reportState == .waiting)
        await owner.flow.retrySharing(live: owner.live)
      }
      owner.wire.before = [:]
      await owner.flow.retrySharing(live: owner.live)
      #expect(
        owner.flow.sharingStatus(live: owner.live).value == "Just you · Waiting to sync")
    }

    @Test func signingOutDuringRosterLookupHidesPreviousMembership() async throws {
      let (owner, _) = try await pair()
      owner.wire.before["log_people"] = { [weak owner] in
        try await owner?.flow.account.signOut()
        #expect(owner?.flow.sharingRoster == nil)
      }
      await owner.flow.checkMembership()
      await owner.flow.refresh()
      #expect(owner.flow.roster == nil && owner.member == nil)
      #expect(owner.flow.sharingStatus(live: owner.live).value == "This iPhone only")
    }
  }

  extension PracticeLiveSyncTests {
    enum WidgetBindingCase: CaseIterable {
      case owner, completed, otherUser, otherLog, otherJoin, pending, ended, unreadable
      case noUser, signedOut, disconnecting, accountChanged, serverAnswer, demo
    }

    @Test(arguments: WidgetBindingCase.allCases)
    func busyLaunchKeepsOnlyMatchingWidgetBinding(scenario: WidgetBindingCase) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let user = UUID()
      let flow = makeFlow(
        PracticeLiveSync { _, _ in nil }, directory: directory,
        user: scenario == .noUser ? nil : user)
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
        _ = try CareWidgetFile.selectMember(member, in: directory, normalLaunch: true)
      }
      switch scenario {
      case .ended: try file.markEnded()
      case .unreadable: try Data("invalid".utf8).write(to: file.url)
      case .signedOut: try await flow.account.signOut()
      case .disconnecting: flow.disconnectingUser = flow.currentUser
      case .accountChanged: flow.recordedUser = UUID()
      case .serverAnswer: flow.record = try file.read()
      default: break
      }
      await flow.run("Unexpected widget test failure") {
        try await flow.restoreForPush()
        #expect(flow.busy && flow.liveMembership == nil)
        _ = try flow.selectWidgetWithoutLiveMembership(
          in: directory, normalLaunch: scenario != .demo)
        let selection = try CareWidgetFile.selection(in: directory)
        #expect(selection?.member == (scenario == .owner || scenario == .completed ? member : nil))
        #expect(selection?.mode == (scenario == .demo ? .practice : .real))
      }
      #expect(flow.message == nil)
    }

    @Test(arguments: [SyncFailure.offline, .unavailable])
    func failedColdCheckReadsHistoryWithoutEnablingSync(_ failure: SyncFailure) async throws {
      let phone = EncryptedAppPhone(PretendLogServer())
      await phone.create()
      try await phone.sync()
      let member = try #require(phone.member)
      try await phone.log()

      phone.launch()
      await phone.flow.runMembershipCheck {
        _ = try phone.flow.scope()
        throw failure
      }
      let status = phone.flow.sharingStatus(live: phone.live)
      #expect(phone.member == nil && !phone.live.ready)
      #expect(phone.flow.record == nil && phone.flow.roster == nil)
      #expect(status.relationship == "Shared log" && status.showsOfflineIcon)
      #expect(status.lastSuccess != nil && status.lastSuccess != "Never")
      #expect(status.details.contains("1 entry waiting"))
      #expect(status.reportState == .waiting && status.retry == .membership)

      phone.flow.record = CaregiverMembershipRecord(
        logID: member.log, joinID: UUID(), completed: true)
      #expect(phone.flow.sharingStatus(live: phone.live).lastSuccess == nil)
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

    @Test(arguments: [URLError.Code.notConnectedToInternet, .timedOut])
    func goodPassRechecksFailedMembershipOnce(_ code: URLError.Code) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let (wire, probe) = (SharingWire(), ListenerProbe())
      let live = PracticeLiveSync { _, _ in probe }
      let owner = makeFlow(live, directory: directory, user: nil, wire: wire)
      await owner.refresh()
      owner.startCreate()
      await owner.submit(name: "Robin")
      let member = try #require(owner.liveMembership)
      var (failed, confirmed) = (0, 0)
      for call in ["log_status", "my_log_by_nonce"] {
        wire.before[call] = {
          failed += 1
          throw URLError(code)
        }
      }
      wire.after["log_people"] = { confirmed += 1 }
      await owner.checkMembership()
      (failed, confirmed) = (0, 0)
      await live.start(flow: owner, member: member)
      try await wait { failed == 1 && probe.callbacks != nil }
      // Entries sync again before the membership check does. It waits for the next pass.
      try await Task.sleep(for: .milliseconds(50))
      let expected =
        code == .notConnectedToInternet ? "Shared log · Offline" : "Shared log · Couldn’t sync"
      #expect(failed == 1 && owner.sharingStatus(live: live).value == expected)
      wire.before = [:]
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
