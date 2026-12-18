import Core
import Foundation
import Testing

#if DEBUG
  @MainActor
  struct CaregiverFlowTests {
    @Test(arguments: [JoinChoice.archive, .add])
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
      expectLateScanPreservesRequest(flow, code: invite.code)
      await flow.choose(.add)
      #expect(try await journal.load() == original)

      try await owner.approve(logID: logID, userID: userID)
      await flow.refresh()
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

    @Test(arguments: [ExitPath.leave, .remove, .delete])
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
      let file = directory.appending(
        path: "\(user.uuidString)/MembershipPracticeJournal/events.jsonl")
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
        await owner.confirm(.remove(try #require(owner.members.first)), enrollment: ownerJoin)
      case .delete: await owner.confirm(.delete, enrollment: ownerJoin)
      }
      await guest.checkMembership()
      #expect(guest.sharingEnded && guest.liveMembership == nil)
      #expect(stops == (path == .delete ? 2 : 1))
      await owner.checkMembership()
      #expect(owner.members.isEmpty && owner.sharingEnded == (path == .delete))
      let relaunched = launch(user)
      try await expectEndedAfterRelaunch(relaunched)
      relaunched.startCreate()
      await relaunched.submit(name: "Guest")
      #expect(try #require(relaunched.liveMembership).log != binding.log)
      #expect(try Data(contentsOf: file) == bytes)
    }

    enum ExitPath { case leave, remove, delete }

    private func exitFlow(
      _ id: UUID, directory: URL, hub: InMemoryMembershipHub, onStop: @escaping () -> Void
    ) -> CaregiverFlow {
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in })
      let root = directory.appending(path: id.uuidString)
      let file = CaregiverMembershipFile(directory: root, project: "test", userID: id)
      return CaregiverFlow(
        account: account, client: hub.endpoint(userID: id), directory: root, project: "test",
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

    @Test func staleApprovalDoesNotApproveReplacementRequest() async throws {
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
      let stale = try #require(flow.requests.first)
      try await owner.decline(logID: log, userID: guestID, joinID: stale.joinID)
      try await request()
      await flow.decide(stale, approve: true)
      let remaining = try await owner.pendingMembers(logID: log)
      #expect(try #require(remaining.first).joinID != stale.joinID)
    }

    private func join(_ owner: CaregiverFlow, _ guest: CaregiverFlow) async throws {
      owner.startCreate()
      await owner.submit(name: "Owner")
      await owner.makeInvite()
      await guest.refresh()
      guest.scan(try #require(owner.invite).code)
      await guest.submit(name: "Guest")
      await owner.refresh()
      await owner.decide(try #require(owner.requests.first), approve: true)
      await guest.refresh()
      await guest.choose(.add)
    }

    private func expectChoice(_ flow: CaregiverFlow) {
      guard case .choice(let summary) = flow.page else {
        Issue.record("Missing history choice")
        return
      }
      #expect(summary.count == 2)
      #expect(flow.liveMembership == nil)
    }

    private func checkScope(
      _ flow: CaregiverFlow, journal: Journal, userID: UUID, logID: UUID
    ) async throws {
      let member = try #require(flow.liveMembership)
      #expect(member.user == userID && member.log == logID)
      #expect(try flow.practiceJournal(for: member) === journal)
      try await flow.account.signOut()
      #expect(flow.liveMembership == nil)
      #expect(throws: MembershipError.self) { try flow.practiceJournal(for: member) }
    }

    private func expectLateScanPreservesRequest(_ flow: CaregiverFlow, code: String) {
      guard case .waiting = flow.page else {
        Issue.record("Did not recover pending request")
        return
      }
      flow.scan(code)
      guard case .waiting = flow.page else {
        Issue.record("A late scan replaced the pending request")
        return
      }
      #expect(flow.message == "This scan wasn’t used because your sharing status changed.")
    }

    private func expectJoined(_ flow: CaregiverFlow, _ choice: JoinChoice) {
      guard case .joined(let count, let conflicts) = flow.page else {
        Issue.record("Expected joined log after \(choice)")
        return
      }
      #expect(count == (choice == .add ? 2 : 1))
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
#endif
