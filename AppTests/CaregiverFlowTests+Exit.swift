#if DEBUG
  import Core
  import Foundation
  import Testing

  extension CaregiverFlowTests {
    enum ExitReply: CaseIterable {
      case lostBeforeCommit, lostAfterCommit, failedCheck, rejoined
    }

    @Test(arguments: [ExitPath.leave, .end, .remove], ExitReply.allCases)
    func recheckExit(_ path: ExitPath, _ reply: ExitReply) async throws {
      let pair = try ExitPair()
      defer { pair.cleanUp() }
      let owner = pair.owner
      let guest = pair.guest
      for phone in [owner, guest] {
        try await phone.selectedJournal().append(CareEvent(kind: .diaper(.wet)))
      }
      try await join(owner, guest, history: 1)
      let ownerBinding = try #require(owner.liveMembership)
      let guestBinding = try #require(guest.liveMembership)
      let target = try #require(owner.roster?.last?.removalTarget)
      let before = try pair.entries()
      let phone = path == .leave ? guest : owner
      let client = path == .leave ? pair.guestClient : pair.ownerClient
      let binding = try #require(phone.liveMembership)
      let exit: CaregiverFlow.Exit =
        path == .remove ? .remove(target) : (path == .leave ? .leave : .end)
      pair.interrupt(client, path: path, reply: reply, log: binding.log)
      await phone.confirm(exit, enrollment: binding.enrollment)

      if reply == .lostBeforeCommit {
        #expect(phone.liveMembership == binding && !phone.sharingEnded)
        #expect(phone.message != nil && phone.membershipFailure == nil)
        #expect(phone.roster?.count == 2)
      } else if reply == .rejoined {
        try await pair.expectRejoined(path, ownerBinding: ownerBinding, guestBinding: guestBinding)
      } else {
        if reply == .failedCheck {
          #expect(phone.liveMembership == binding && !phone.sharingEnded)
          #expect(phone.message != nil && phone.membershipFailure != nil)
          #expect(try phone.scope().file.read()?.joinID == binding.join)
          client.failRoster = false
          pair.hub.checkRecovery = {}
          await phone.retrySharing(live: PracticeLiveSync { _, _ in nil })
        }
        try await pair.expectExit(path, ownerBinding: ownerBinding)
      }
      #expect(try pair.entries() == before)
    }

    /// The question stays open while sharing moves on to another log with the same caregiver ID.
    @Test(arguments: [ExitPath.leave, .end, .remove])
    func questionAboutOneLogNeverEndsTheNext(_ path: ExitPath) async throws {
      let pair = try ExitPair(makeJoinID: Self.fixedJoinIDs())
      defer { pair.cleanUp() }
      try await join(pair.owner, pair.guest)
      let phone = path == .leave ? pair.guest : pair.owner
      let asked = try #require(phone.enrollment)
      let target = try #require(pair.owner.roster?.last?.removalTarget)
      await pair.owner.confirm(.end, enrollment: try #require(pair.owner.enrollment))
      await pair.guest.refresh()
      try await join(pair.owner, pair.guest)
      let binding = try #require(phone.liveMembership)
      #expect(binding.join == asked.join && binding.log != asked.log)
      #expect(pair.owner.roster?.last?.removalTarget == target)

      pair.ownerClient.beforeExit = { Issue.record("Unexpected owner exit") }
      pair.guestClient.beforeExit = { Issue.record("Unexpected guest exit") }
      let exit: CaregiverFlow.Exit =
        path == .remove ? .remove(target) : (path == .leave ? .leave : .end)
      await phone.confirm(exit, enrollment: asked)
      #expect(phone.liveMembership == binding && !phone.sharingEnded)
      #expect(phone.roster?.count == 2)
    }

    /// Two people, who keep their caregiver IDs in every log.
    private static func fixedJoinIDs() -> () -> UUID {
      let ids = [UUID(), UUID()]
      var next = 0
      return {
        defer { next += 1 }
        return ids[next % 2]
      }
    }

    @Test func onlyShownOwnerCanEndAndSignOutKeepsEnrollment() async throws {
      let pair = try ExitPair()
      defer { pair.cleanUp() }
      try await join(pair.owner, pair.guest)
      let binding = try #require(pair.owner.liveMembership)
      pair.ownerClient.beforeExit = { Issue.record("Unexpected owner exit") }
      pair.guestClient.beforeExit = { Issue.record("Unexpected guest exit") }
      await pair.owner.confirm(.end, enrollment: .init(log: binding.log, join: UUID()))
      await pair.guest.confirm(.end, enrollment: try #require(pair.guest.enrollment))
      try await pair.owner.account.signOut()
      await pair.owner.refresh()
      #expect(pair.owner.liveMembership == nil)
      await pair.owner.signIn()
      #expect(pair.owner.liveMembership == binding)
      #expect(pair.owner.roster?.count == 2)
    }
  }

  @MainActor
  private struct ExitPair {
    typealias ExitPath = CaregiverFlowTests.ExitPath
    let hub: InMemoryMembershipHub
    let owner: CaregiverFlow
    let guest: CaregiverFlow
    let ownerClient: HistoryClient
    let guestClient: HistoryClient
    let root: URL
    let ownerKey = UUID()
    let guestKey = UUID()

    init(makeJoinID: @escaping () -> UUID = { UUID() }) throws {
      let directory = try FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appending(path: UUID().uuidString)
      root = directory
      hub = InMemoryMembershipHub(makeJoinID: makeJoinID)
      ownerClient = HistoryClient(hub.endpoint(userID: UUID()))
      guestClient = HistoryClient(hub.endpoint(userID: UUID()))
      func phone(_ client: HistoryClient, _ key: UUID) -> CaregiverFlow {
        let folder = directory.appending(path: key.uuidString)
        return CaregiverFlow(
          account: SessionAccountService(
            state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in }),
          client: client, directory: folder, project: "test",
          realJournal: Journal(url: folder.appending(path: "private/events.jsonl")),
          recoveryKey: { _, _, _ in key })
      }
      owner = phone(ownerClient, ownerKey)
      guest = phone(guestClient, guestKey)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    func entries() throws -> [Data] {
      try [ownerKey, guestKey].map {
        let file = root.appending(path: "\($0.uuidString)/private/events.jsonl")
        return try Data(contentsOf: file)
      }
    }

    func interrupt(
      _ client: HistoryClient, path: ExitPath, reply: CaregiverFlowTests.ExitReply, log: UUID
    ) {
      let owner = ownerClient.base
      let guest = guestClient.base
      switch reply {
      case .lostBeforeCommit: client.beforeExit = { throw URLError(.networkConnectionLost) }
      case .failedCheck:
        if path == .remove {
          client.failRoster = true
        } else {
          hub.checkRecovery = { throw MembershipError.unavailable }
        }
      default: break
      }
      client.afterExit = { [ownerKey, guestKey] in
        if reply == .rejoined {
          if path == .end {
            _ = try await owner.createLog(displayName: "Owner", caregiverID: ownerKey)
          } else {
            let invite = try await owner.createInvite(logID: log)
            _ = try await guest.acceptInvite(
              code: invite.code, displayName: "Guest", caregiverID: guestKey)
          }
        }
        throw URLError(.networkConnectionLost)
      }
    }

    func expectRejoined(
      _ path: ExitPath, ownerBinding: CaregiverFlow.LiveMembership,
      guestBinding: CaregiverFlow.LiveMembership
    ) async throws {
      if path == .remove {
        #expect(owner.liveMembership == ownerBinding && owner.message == nil)
        let newTarget = try #require(owner.roster?.last?.removalTarget)
        #expect(newTarget.joinID != guestBinding.join)
        await guest.refresh()
      }
      let phone = path == .end ? owner : guest
      let old = path == .end ? ownerBinding : guestBinding
      let next = try #require(phone.enrollment)
      #expect(next.join != old.join && !phone.sharingEnded)
      #expect(try phone.scope().file.read()?.joinID == next.join)
      if path == .end {
        guard case .choice = phone.page, phone.liveMembership == nil else {
          Issue.record("A new log needs a fresh choice")
          return
        }
      } else {
        // Same log, nothing new on this phone: no question.
        #expect(phone.liveMembership?.enrollment == next)
      }
    }

    func expectExit(_ path: ExitPath, ownerBinding: CaregiverFlow.LiveMembership) async throws {
      if path == .leave { await owner.checkMembership() } else { await guest.checkMembership() }
      #expect(owner.message == nil && guest.message == nil)
      #expect(guest.sharingEnded && guest.liveMembership == nil)
      if path == .end {
        #expect(owner.sharingEnded && owner.liveMembership == nil)
        #expect(try await ownerClient.leftoverLogs().map(\.id) == [ownerBinding.log])
      } else {
        #expect(owner.liveMembership == ownerBinding)
        #expect(owner.roster?.count == 1 && owner.roster?.first?.isSelf == true)
      }
    }
  }
#endif
