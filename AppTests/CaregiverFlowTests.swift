import Core
import Foundation
import Testing

#if DEBUG
  @MainActor
  struct CaregiverFlowTests {
    @Test(.practiceSync, arguments: [JoinChoice.archive, .add])
    func spentInviteHoldsHistoryUntilChoice(_ choice: JoinChoice) async throws {
      let directory = try FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let real = Journal(url: directory.appending(path: "private/events.jsonl"))
      let journal = try SharingJournal.select(directory: directory, realJournal: real)
      _ = try await journal.prepareSharing()
      let recoveryKey = UUID()
      let hub = InMemoryMembershipHub()
      let ownerID = UUID()
      let userID = UUID()
      let owner = hub.endpoint(userID: ownerID)
      let guest = hub.endpoint(userID: userID)
      let logID = UUID()
      let original = try await journal.load()
      let local = try #require(original.first)
      let entry = CareEvent(id: local.id, kind: .note("Sample shared entry"))
      let line = try #require(String(data: JSONEncoder().encode(entry), encoding: .utf8))
      hub.seed(logID: logID, ownerID: ownerID, lines: [line])
      let invite = try await owner.createInvite(logID: logID)
      _ = try await guest.acceptInvite(
        code: invite.code, displayName: "Sample", caregiverID: recoveryKey)
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in })
      func launch() -> CaregiverFlow {
        CaregiverFlow(
          account: account, client: guest, directory: directory, project: "test", realJournal: real,
          recoveryKey: { _, _, _ in recoveryKey })
      }

      // No app response or membership file survived redemption.
      let flow = launch()
      await flow.refresh()
      #expect(flow.liveMembership == nil)
      expectChoice(flow)
      await flow.scan(invite.code)
      #expect(flow.message == "This scan wasn’t used because your sharing status changed.")
      expectChoice(flow)
      #expect(try await journal.load() == original)
      await flow.choose(choice)
      expectJoined(flow, choice)

      try CaregiverMembershipFile(directory: directory, project: "test", userID: userID).clear()
      let resumed = launch()
      await resumed.refresh()
      expectJoined(resumed, choice)
      try await checkScope(resumed, journal: journal, userID: userID, logID: logID)
      #expect(try await journal.load() == (choice == .add ? original : [entry]))
      #expect(!(FileManager.default.fileExists(atPath: directory.appending(path: "private").path)))
    }

    @Test(arguments: [ExitPath.leave, .remove, .end, .delete])
    func confirmedExitKeepsEntriesAndCanRestart(_ path: ExitPath) async throws {
      let directory = try FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      var offline = false
      let hub = InMemoryMembershipHub(checkStatus: {
        if offline { throw MembershipError.unavailable }
      })
      let user = UUID()
      var stops = 0
      func launch(_ id: UUID) -> CaregiverFlow {
        exitFlow(id, directory: directory, hub: hub) { stops += 1 }
      }
      let owner = launch(UUID())
      let guest = launch(user)
      try await join(owner, guest)
      let binding = try #require(guest.liveMembership)
      let folder = binding.practice ? "MembershipPracticeJournal" : "private"
      let file = directory.appending(path: "\(user.uuidString)/\(folder)/events.jsonl")
      let bytes = try Data(contentsOf: file)
      offline = true
      await guest.checkMembership()
      #expect(guest.message == "Couldn't sync. Tap to retry.")
      #expect(guest.liveMembership == binding && !guest.sharingEnded)
      offline = false
      let ownerJoin = try #require(owner.enrollment)
      switch path {
      case .leave: await guest.confirm(.leave, enrollment: binding.join)
      case .remove:
        let target = try #require(owner.roster?.last?.removalTarget)
        await owner.confirm(.remove(target), enrollment: ownerJoin)
      case .end: await owner.confirm(.end, enrollment: ownerJoin)
      case .delete: await owner.confirm(.delete, enrollment: ownerJoin)
      }
      await guest.checkMembership()
      #expect(guest.sharingEnded && guest.liveMembership == nil)
      await owner.checkMembership()
      let bothEnded = path == .end || path == .delete
      #expect(stops == (bothEnded ? 2 : 1))
      #expect(guest.roster == nil)
      #expect(owner.roster?.count == (bothEnded ? nil : 1))
      #expect(owner.sharingEnded == bothEnded)
      let relaunched = launch(user)
      try await expectEndedAfterRelaunch(relaunched)
      relaunched.startCreate()
      await relaunched.submit(name: "Guest")
      #expect(try #require(relaunched.liveMembership).log != binding.log)
      #expect(try Data(contentsOf: file) == bytes)
    }

    enum ExitPath { case leave, remove, end, delete }

    func exitFlow(
      _ id: UUID, directory: URL, hub: InMemoryMembershipHub, onStop: @escaping () -> Void
    ) -> CaregiverFlow {
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in })
      let root = directory.appending(path: id.uuidString)
      let file = CaregiverMembershipFile(directory: root, project: "test", userID: id)
      return CaregiverFlow(
        account: account, client: hub.endpoint(userID: id, practice: !SyncPolicy.realDataEnabled),
        directory: root, project: "test",
        realJournal: Journal(url: root.appending(path: "private/events.jsonl")),
        recoveryKey: { marker, _, _ in marker },
        stopSync: {
          #expect((try? file.hasEnded()) == true)
          onStop()
        })
    }

    private func expectEndedAfterRelaunch(_ flow: CaregiverFlow) async throws {
      try await flow.restoreForPush()
      #expect(flow.liveMembership == nil)
      await flow.refresh()
      #expect(flow.sharingEnded && flow.liveMembership == nil)
    }

    @Test func staleRemoveDoesNotRemoveReplacementMembership() async throws {
      let directory = try FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let hub = InMemoryMembershipHub()
      let owner = hub.endpoint(userID: UUID())
      let guestID = UUID()
      let guest = hub.endpoint(userID: guestID)
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in })
      let flow = CaregiverFlow(
        account: account, client: owner, directory: directory, project: "test",
        realJournal: Journal(url: directory.appending(path: "events.jsonl")),
        recoveryKey: { marker, _, _ in marker })
      flow.startCreate()
      await flow.submit(name: "Owner")
      let log = try #require(flow.liveMembership).log
      func request() async throws {
        let invite = try await owner.createInvite(logID: log)
        _ = try await guest.acceptInvite(
          code: invite.code, displayName: "Guest", caregiverID: UUID())
      }
      try await request()
      await flow.refresh()
      let stale = try #require(flow.roster?.last?.removalTarget)
      try await guest.leave(logID: log, joinID: stale.joinID)
      try await request()
      await flow.confirm(.remove(stale), enrollment: try #require(flow.enrollment))
      let remaining = try await owner.roster(logID: log)
      #expect(try #require(remaining.last?.removalTarget).joinID != stale.joinID)
    }

    func join(
      _ owner: CaregiverFlow, _ guest: CaregiverFlow,
      history: Int = SyncPolicy.realDataEnabled ? 0 : 2
    ) async throws {
      owner.startCreate()
      await owner.submit(name: "Owner")
      await owner.makeInvite()
      await guest.refresh()
      await guest.scan(try #require(owner.invite).code)
      guard case .join(nil) = guest.page else {
        Issue.record("Expected a name prompt")
        return
      }
      await guest.submit(name: "Guest")
      expectChoice(guest, history: history)
      let status = guest.sharingStatus(live: PracticeLiveSync { _, _ in nil })
      #expect(status.value == "Shared with Owner · Finish setup")
      await owner.refresh()
      try expectRoster(owner, ownerDevice: true)
      await guest.choose(.add)
      try expectRoster(guest, ownerDevice: false)
    }

    private func expectChoice(
      _ flow: CaregiverFlow, history: Int = SyncPolicy.realDataEnabled ? 0 : 2
    ) {
      guard case .choice(let summary) = flow.page else {
        Issue.record("Missing history choice")
        return
      }
      #expect(summary.count == history)
      #expect(flow.liveMembership == nil)
    }

    private func checkScope(
      _ flow: CaregiverFlow, journal: Journal, userID: UUID, logID: UUID
    ) async throws {
      let member = try #require(flow.liveMembership)
      #expect(member.user == userID && member.log == logID)
      #expect(try flow.practiceJournal(for: member) === journal)
      try await flow.account.signOut()
      await flow.refresh()
      #expect(flow.roster == nil)
      #expect(flow.liveMembership == nil)
      #expect(throws: MembershipError.self) { try flow.practiceJournal(for: member) }
    }

    private func expectJoined(_ flow: CaregiverFlow, _ choice: JoinChoice) {
      guard case .joined(let conflicts) = flow.page else {
        Issue.record("Expected joined log after \(choice)")
        return
      }
      #expect(conflicts == (choice == .add ? 1 : nil))
    }

    #if canImport(CryptoKit)
      @Test
      func recoveryKeyCannotLinkProjectsOrAccounts() {
        let marker = UUID()
        let user = UUID()
        let key = CaregiverIdentity.recoveryKey(marker: marker, user: user, project: "first")
        #expect(key != marker)
        #expect(key == CaregiverIdentity.recoveryKey(marker: marker, user: user, project: "first"))
        #expect(
          key != CaregiverIdentity.recoveryKey(marker: marker, user: UUID(), project: "first"))
        #expect(key != CaregiverIdentity.recoveryKey(marker: marker, user: user, project: "second"))
      }

    #endif
  }

  extension CaregiverFlowTests {
    private func expectRoster(_ flow: CaregiverFlow, ownerDevice: Bool) throws {
      let entries = try #require(flow.roster)
      #expect(entries.map(\.displayName) == ["Owner", "Guest"])
      #expect(entries.map(\.role) == [.owner, .partner])
      #expect(entries.map(\.isSelf) == [ownerDevice, !ownerDevice])
      #expect(entries.compactMap(\.removalTarget).count == (ownerDevice ? 1 : 0))
    }

    @Test func unavailableRosterRetriesButForbiddenEndsSharing() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      var failures: [MembershipError?] = [.unavailable, nil, .forbidden]
      let hub = InMemoryMembershipHub(checkRoster: {
        if let failure = failures.removeFirst() { throw failure }
      })
      let flow = exitFlow(UUID(), directory: directory, hub: hub) {}
      flow.startCreate()
      await flow.submit(name: "Sample")
      let binding = try #require(flow.liveMembership)
      #expect(flow.roster == nil && !flow.sharingEnded)
      let live = PracticeLiveSync { _, _ in nil }
      #expect(flow.sharingStatus(live: live).retry == .roster)
      await flow.retrySharing(live: live)
      #expect(flow.roster?.first?.displayName == "Sample")
      #expect(flow.liveMembership == binding)
      await flow.checkMembership()
      #expect(flow.roster == nil && flow.sharingEnded && flow.liveMembership == nil)
    }

    @Test(arguments: [true, false])
    func lateRosterCannotReplaceNewEnrollment(sameLog: Bool) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      var switchEnrollment: (() -> Void)?
      let hub = InMemoryMembershipHub(checkRoster: {
        await Task.yield()
        switchEnrollment?()
      })
      let flow = exitFlow(UUID(), directory: directory, hub: hub) {}
      flow.startCreate()
      await flow.submit(name: "Sample")
      let old = try #require(flow.record)
      #expect(flow.roster != nil)
      switchEnrollment = { [weak flow] in
        flow?.record = CaregiverMembershipRecord(
          logID: sameLog ? old.logID : UUID(), joinID: sameLog ? UUID() : old.joinID)
      }
      await flow.checkMembership()
      #expect(flow.record != old && flow.roster == nil)
      #expect(flow.liveMembership == nil)
      let status = flow.sharingStatus(live: PracticeLiveSync { _, _ in nil })
      #expect(!status.value.contains("Just you"))
    }

    @Test func namesStayOutOfSharedPayloads() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let hub = InMemoryMembershipHub()
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      let guest = exitFlow(UUID(), directory: directory, hub: hub) {}
      try await join(owner, guest)
      let member = try #require(guest.liveMembership)
      let events = try await guest.practiceJournal(for: member).load()
      let widget = WidgetSnapshot(
        summary: Summary(events: events), generatedAt: .now, practice: true)
      let report = DiagnosticsReport(
        version: "1", build: "1", iOSVersion: "27", syncState: .waiting, backupShared: false,
        account: guest.account.state)
      var payloads = try [
        JSONEncoder().encode(widget), JSONEncoder().encode(member), Data(report.text.utf8),
      ]
      #if canImport(ActivityKit)
        let timer = FeedTimerAttributes(sessionID: UUID().uuidString, byID: member.join.uuidString)
        payloads.append(try JSONEncoder().encode(timer))
      #endif
      for entry in try #require(guest.roster) {
        #expect(payloads.allSatisfy { $0.range(of: Data(entry.displayName.utf8)) == nil })
      }
    }

    @Test(arguments: [true, false])
    func secondDeviceNeedsItsOwnChoice(ownerDevice: Bool) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let hub = InMemoryMembershipHub()
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      let guest = exitFlow(UUID(), directory: directory, hub: hub) {}
      try await join(owner, guest)
      let first = ownerDevice ? owner : guest
      let binding = try #require(first.liveMembership)
      func launch() -> CaregiverFlow {
        exitFlow(binding.user, directory: directory.appending(path: "second"), hub: hub) {}
      }
      await owner.makeInvite()
      let code = try #require(owner.invite).code
      let second = launch()
      await second.refresh()
      await second.scan(code)
      guard case .join(let name?) = second.page else {
        Issue.record("Expected the existing name")
        return
      }
      #expect(name == (ownerDevice ? "Owner" : "Guest"))
      await second.submit(name: name)
      expectChoice(second)
      let resumed = launch()
      try await resumed.restoreForPush()
      #expect(resumed.liveMembership == nil)
      await resumed.refresh()
      await checkSecondDeviceRole(resumed, owner: ownerDevice, enrollment: binding.join)
      expectChoice(resumed)
      await resumed.choose(.archive)
      #expect(resumed.liveMembership == binding)
      try expectRoster(resumed, ownerDevice: ownerDevice)
      let completed = launch()
      await completed.refresh()
      #expect(completed.liveMembership == binding)
      if ownerDevice {
        guard case .owner = completed.page else {
          Issue.record("Missing owner controls")
          return
        }
      }
      await owner.refresh()
      try expectRoster(owner, ownerDevice: true)
      try expectRoster(completed, ownerDevice: ownerDevice)

      let other = exitFlow(UUID(), directory: directory, hub: hub) {}
      await other.refresh()
      await other.scan(code)
      await other.submit(name: "Other")
      #expect(other.message == "This invite can’t be used. Ask your partner for a new code.")
      #expect(other.liveMembership == nil && other.record == nil)
    }
  }
#endif
