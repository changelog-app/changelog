#if DEBUG
  import Core
  import Foundation
  import Testing

  extension CaregiverFlowTests {
    enum ExitPath: CaseIterable { case leave, end, remove }

    private func exit(
      _ path: ExitPath, _ owner: EncryptedAppPhone
    ) throws -> CaregiverFlow.Exit {
      switch path {
      case .leave: .leave
      case .end: .end
      case .remove: .remove(try #require(owner.flow.roster?.compactMap(\.removalTarget).first))
      }
    }

    private func call(_ path: ExitPath) -> String { path == .end ? "logs" : "members" }

    private var lost: SharingWire.Hook { { throw URLError(.networkConnectionLost) } }

    /// It reached the server, but neither the answer nor the check after it comes back.
    @Test(arguments: ExitPath.allCases)
    func exitWithoutAnyAnswerIsSettledByTheRetry(_ path: ExitPath) async throws {
      let (owner, guest) = try await pair()
      let phone = path == .leave ? guest : owner
      let binding = try #require(phone.member)
      let entry = try await guest.log()
      let exit = try exit(path, owner)
      phone.wire.after[call(path)] = { [lost] in
        for check in ["my_log_by_nonce", "log_status", "log_people"] {
          phone.wire.before[check] = lost
        }
        try await lost()
      }
      await phone.flow.confirm(exit, enrollment: binding.enrollment)
      #expect(phone.member == binding && !phone.flow.sharingEnded)
      #expect(phone.flow.message != nil && phone.flow.membershipFailure != nil)

      (phone.wire.before, phone.wire.after) = ([:], [:])
      await phone.flow.retrySharing(live: phone.live)
      await (path == .leave ? owner : guest).flow.refresh()
      #expect(guest.flow.sharingEnded && guest.member == nil)
      #expect(owner.flow.sharingEnded == (path == .end))
      if path != .end { #expect(owner.flow.roster?.map(\.isSelf) == [true]) }
      #expect(try await guest.entries() == [entry.id])
    }

    /// Removed, and back with a new code before the owner's answer arrives.
    @Test func removedAndRejoinedKeepsTheNewEnrollment() async throws {
      let (owner, guest) = try await pair()
      let old = try #require(guest.member)
      let removal = try exit(.remove, owner)
      let (server, account) = (server, guest.phone.account)
      let bytes = try #require(owner.phone.key(of: old.log))
      let key = try #require(LogKey(logID: old.log, bytes: bytes))
      owner.wire.after["members"] = { [lost] in
        let code = LogKeyCode(key: key, invite: server.invite(to: old.log))
        let other = LogTestPhone(server, account: account)
        _ = try await other.membership.join(code, name: "Sage", nonce: other.nonce)
        try await lost()
      }
      await owner.flow.confirm(removal, enrollment: try #require(owner.flow.enrollment))
      let target = try #require(owner.flow.roster?.compactMap(\.removalTarget).first)
      #expect(target.joinID != old.join)
      #expect(server.state.logs[old.log]?.members.count == 2)
    }

    /// The question stays open while sharing moves on to another log with the same caregiver ID.
    @Test(arguments: ExitPath.allCases)
    func questionAboutOneLogNeverEndsTheNext(_ path: ExitPath) async throws {
      let (owner, guest) = try await pair()
      let phone = path == .leave ? guest : owner
      let asked = try #require(phone.flow.enrollment)
      let question = try exit(path, owner)
      await owner.flow.confirm(.end, enrollment: try #require(owner.flow.enrollment))
      await guest.flow.refresh()
      await owner.create()
      try await guest.join(owner)
      let binding = try #require(phone.member)
      #expect(binding.join == asked.join && binding.log != asked.log)

      let calls = server.calls.count
      await phone.flow.confirm(question, enrollment: asked)
      #expect(phone.member == binding && !phone.flow.sharingEnded)
      #expect(!server.calls.dropFirst(calls).contains(call(path)))
      #expect(server.state.logs[binding.log]?.members.count == 2)
    }

    @Test func onlyShownOwnerCanEndAndSignOutKeepsEnrollment() async throws {
      let (owner, guest) = try await pair()
      let binding = try #require(owner.member)
      await owner.flow.confirm(.end, enrollment: .init(log: binding.log, join: UUID()))
      await guest.flow.confirm(.end, enrollment: try #require(guest.flow.enrollment))
      #expect(server.state.logs[binding.log]?.members.count == 2)
      try await owner.flow.account.signOut()
      await owner.flow.refresh()
      #expect(owner.member == nil)
      await owner.flow.signIn()
      #expect(owner.member == binding && owner.flow.roster?.count == 2)
    }
  }
#endif
