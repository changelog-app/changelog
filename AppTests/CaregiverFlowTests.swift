import Core
import Foundation
import Testing

#if DEBUG
  @MainActor
  struct CaregiverFlowTests {
    @Test
    func spentInviteRecoversWithoutHistoryAccessUntilApprovalAndChoice() async throws {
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
      let entry = CareEvent(kind: .note("Sample shared entry"))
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
      expectLateScanPreservesRequest(flow, code: invite.code)
      await flow.choose(.add)
      #expect(!(try await journal.load()).contains(where: { $0.id == entry.id }))

      try await owner.approve(logID: logID, userID: userID)
      await flow.refresh()
      guard case .choice(let summary) = flow.page else {
        Issue.record("Missing history choice")
        return
      }
      #expect(summary.count == 2)
      #expect(!(try await journal.load()).contains(where: { $0.id == entry.id }))
      await flow.choose(.archive)
      expectArchived(flow)

      try CaregiverMembershipFile(directory: directory, project: "test", userID: userID).clear()
      let resumed = launch()
      await resumed.refresh()
      expectArchived(resumed)
      #expect(!(FileManager.default.fileExists(atPath: directory.appending(path: "private").path)))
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

    private func expectArchived(_ flow: CaregiverFlow) {
      guard case .joined(let count) = flow.page else {
        Issue.record("Expected joined log after Archive")
        return
      }
      #expect(count == 1)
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
