import Core
import Foundation
import Testing

extension LogMembershipTests {
  // MARK: Join

  @Test func joinsWithACode() async throws {
    let (owner, code) = try await otherLog(on: server)
    let phone = LogTestPhone(server)
    let sent = server.calls.count
    let entered = try await phone.membership.join(code, name: "Sage", nonce: phone.nonce)
    #expect(server.calls.dropFirst(sent) == ["my_log_by_nonce", "look_at_invite", "join_log"])
    #expect(entered.log.others.map(\.userID) == [owner.account])
    #expect(phone.key(of: code.key.logID) == code.key.bytes)
    #expect(!isUnused(code, on: server))
    let again = try await phone.membership.join(code, name: "Sage", nonce: phone.nonce)
    #expect(again == entered)
  }

  @Test func joinNeverMakesASecondMembership() async throws {
    let clean = PretendLogServer()
    let first = try await otherLog(on: clean)
    let guest = LogTestPhone(clean)
    let sent = clean.requests.count
    _ = try await guest.membership.join(first.code, name: "Sage", nonce: guest.nonce)
    let all = interruptions(
      requests: clean.requests.count - sent, keychainCalls: guest.keychainCalls)
    for interruption in all {
      let server = PretendLogServer()
      let (owner, code) = try await otherLog(on: server)
      let phone = LogTestPhone(server)
      let entered = try await twice(phone, interruption) {
        try await phone.membership.join(code, name: "Sage", nonce: phone.nonce)
      }
      #expect(entered.log.logID == code.key.logID, "\(interruption)")
      let members = server.state.logs[code.key.logID]?.members.map(\.user)
      #expect(members == [owner.account, phone.account], "\(interruption)")
      #expect(server.state.logs.count == 1, "\(interruption)")
      #expect(phone.key(of: code.key.logID) == code.key.bytes, "\(interruption)")
    }
  }

  /// The first run's request arrives after the second run asked where this phone is, right before
  /// it looks at the invite or uses it.
  @Test(arguments: [2, 3])
  func aLateJoinBetweenTheTwoLookups(request: Int) async throws {
    let (_, code) = try await otherLog(on: server)
    let phone = LogTestPhone(server)
    let sent = server.requests.count
    server.fail(sent + 3, .late(before: sent + 3 + request))
    let join = { _ = try await phone.membership.join(code, name: "Sage", nonce: phone.nonce) }
    #expect(await failure(join) == .request(.unavailable))
    #expect(await failure(join) == nil)
    let calls = server.calls.dropFirst(sent + 3)
    #expect(
      Array(calls)
        == ["my_log_by_nonce", "look_at_invite"] + (request == 3 ? ["join_log"] : [])
        + ["my_log_by_nonce"])
  }

  @Test func aCodeThatDoesntFitLeavesTheInvite() async throws {
    let (_, code) = try await otherLog(on: server)
    let phone = LogTestPhone(server)
    let wrong = try #require(LogKey(logID: code.key.logID, bytes: Data(count: 32)))
    for key in [wrong, LogKey()] {
      let code = LogKeyCode(key: key, invite: code.invite)
      #expect(
        await failure {
          _ = try await phone.membership.join(code, name: "Sage", nonce: phone.nonce)
        }
          == .codeDoesNotFit)
      #expect(phone.key(of: key.logID) == nil)
    }
    #expect(isUnused(code, on: server))
    #expect(!server.calls.contains("join_log"))
  }

  @Test func whatElseLeavesTheInvite() async throws {
    let (_, code) = try await otherLog(on: server)
    let phone = LogTestPhone(server)
    func join(_ code: LogKeyCode, _ name: String = "Sage") async -> LogMembership.Failure? {
      await failure { _ = try await phone.membership.join(code, name: name, nonce: phone.nonce) }
    }
    #expect(await join(code, "") == .invalidName)
    #expect(await join(LogKeyCode(key: code.key)) == .codeWithoutInvite)
    phone.fail(1, .refuse)
    #expect(await join(code) == .keyNotSaved)
    phone.relaunch()
    #expect(!server.calls.contains("join_log"))
    let own = try await phone.membership.start(name: "Sage", nonce: phone.nonce)
    #expect(await join(code) == .inAnotherLog)
    #expect(isUnused(code, on: server))
    #expect(phone.key(of: code.key.logID) == nil)
    #expect(phone.key(of: own.log.logID) != nil)
  }

  @Test func anInviteThatIsNoLongerGood() async throws {
    let (_, code) = try await otherLog(on: server)
    server.change { state in
      for key in state.invites.keys { state.invites[key] = .init(log: code.key.logID, expires: 0) }
    }
    let phone = LogTestPhone(server)
    #expect(
      await failure { _ = try await phone.membership.join(code, name: "Sage", nonce: phone.nonce) }
        == .request(.invalidInvite))
  }

  /// This phone is in the log already, and its key is wrong or gone: the code brings it.
  @Test func joiningAgainComparesBeforeItSaves() async throws {
    let (_, code) = try await otherLog(on: server)
    let phone = LogTestPhone(server)
    _ = try await phone.membership.join(code, name: "Sage", nonce: phone.nonce)
    for lost in [nil, Data(count: 32)] {
      phone.keep(lost, for: code.key.logID)
      let wrong = LogKeyCode(
        key: LogKey(logID: code.key.logID, bytes: Data(count: 32))!, invite: code.invite)
      let failure = await failure {
        _ = try await phone.membership.join(wrong, name: "Sage", nonce: phone.nonce)
      }
      #expect(failure == .codeDoesNotFit)
      #expect(phone.key(of: code.key.logID) == lost)
      _ = try await phone.membership.join(code, name: "Sage", nonce: phone.nonce)
      #expect(phone.key(of: code.key.logID) == code.key.bytes)
    }
  }
}
