import Core
import Foundation
import Testing

#if canImport(Supabase)
  import Supabase
#endif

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
      case .end:
        try await owner.scope().client.endSharing(logID: binding.log)
      case .delete: await owner.confirm(.delete, enrollment: ownerJoin)
      }
      await guest.checkMembership()
      #expect(guest.sharingEnded && guest.liveMembership == nil)
      await owner.checkMembership()
      let bothEnded = path == .end || path == .delete
      #expect(stops == (bothEnded ? 2 : 1))
      #expect(owner.members.isEmpty && owner.sharingEnded == bothEnded)
      let relaunched = launch(user)
      try await expectEndedAfterRelaunch(relaunched)
      relaunched.startCreate()
      await relaunched.submit(name: "Guest")
      #expect(try #require(relaunched.liveMembership).log != binding.log)
      #expect(try Data(contentsOf: file) == bytes)
    }

    enum ExitPath { case leave, remove, end, delete }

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
      let stale = try #require(flow.members.first)
      try await guest.leave(logID: log, joinID: stale.joinID)
      try await request()
      await flow.confirm(.remove(stale), enrollment: try #require(flow.enrollment))
      let remaining = try await owner.activeMembers(logID: log)
      #expect(try #require(remaining.first).joinID != stale.joinID)
    }

    private func join(_ owner: CaregiverFlow, _ guest: CaregiverFlow) async throws {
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
      expectChoice(guest)
      await owner.refresh()
      #expect(owner.members.map(\.displayName) == ["Guest"])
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

  extension CaregiverFlowTests {
    #if canImport(Supabase)
      @Test func lostEndReplyRetriesTheSameRPCWithoutCheckingStatus() async throws {
        let logID = UUID()
        let url = try #require(URL(string: "https://example.invalid/rest/v1"))
        let server = EndServer()
        let database = PostgrestClient(
          url: url, fetch: { try await server.respond(to: $0, logID: logID) }, retryEnabled: false)
        let endpoint = PostgrestMembership(database: database, caller: UUID(), practice: true)
        try await endpoint.endSharing(logID: logID)
        #expect(await server.attempts == 2)
      }

      private actor EndServer {
        private(set) var attempts = 0

        func respond(to request: URLRequest, logID: UUID) throws -> (Data, URLResponse) {
          let url = try #require(request.url)
          #expect(url.path == "/rest/v1/rpc/end_sharing")
          #expect(request.httpMethod == "POST")
          let body = try #require(request.httpBody)
          let params = try JSONDecoder().decode([String: AnyJSON].self, from: body)
          #expect(params == ["log_id": .string(logID.uuidString), "practice": .bool(true)])
          attempts += 1
          if attempts == 1 { throw URLError(.networkConnectionLost) }
          let response = try #require(
            HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
          return (Data(#""2026-12-21T08:30:00.000001+00:00""#.utf8), response)
        }
      }
    #endif

    @Test(arguments: [true, false])
    func secondDeviceNeedsItsOwnChoice(ownerDevice: Bool) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let hub = InMemoryMembershipHub()
      let ownerID = UUID()
      let guestID = UUID()
      let owner = exitFlow(ownerID, directory: directory, hub: hub) {}
      let guest = exitFlow(guestID, directory: directory, hub: hub) {}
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
      expectChoice(resumed)
      #expect(resumed.isOwner == ownerDevice)
      await resumed.choose(.archive)
      #expect(resumed.liveMembership == binding)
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
      #expect(owner.members.map(\.displayName) == ["Guest"])

      let other = exitFlow(UUID(), directory: directory, hub: hub) {}
      await other.refresh()
      await other.scan(code)
      await other.submit(name: "Other")
      #expect(other.message == "This invite can’t be used. Ask your partner for a new code.")
      #expect(other.liveMembership == nil && other.record == nil)
    }
  }
#endif
