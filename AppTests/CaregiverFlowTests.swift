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
