import Core
import Foundation
import Testing

struct LogMembershipTests {
  let server = PretendLogServer()

  /// Whatever interrupts the first run, then the app starts again.
  enum Interruption {
    case request(Int, PretendLogServer.Fault)
    case keychain(Int, LogTestPhone.KeychainFault)
  }

  /// Every request and Keychain call of a run that has this many, each failing in every way.
  func interruptions(requests: Int, keychainCalls: Int) -> [Interruption] {
    let network = (1...requests).flatMap { number -> [Interruption] in
      let late = (1...4).map { PretendLogServer.Fault.late(before: number + $0) }
      let faults = [.offline, .loseAnswer, .status(503), .late(before: .max)] + late
      return faults.map { .request(number, $0) }
    }
    let keychain = (1...keychainCalls).flatMap { number -> [Interruption] in
      [.refuse, .endBefore, .endAfter].map { .keychain(number, $0) }
    }
    return network + keychain
  }

  /// Runs once with the fault, starts the app again and runs once more without.
  func twice<Result>(
    _ phone: LogTestPhone, _ interruption: Interruption, _ run: () async throws -> Result
  ) async throws -> Result {
    switch interruption {
    case .request(let number, let fault):
      phone.server.fail(phone.server.requests.count + number, fault.after(phone.server))
    case .keychain(let number, let fault): phone.fail(number, fault)
    }
    _ = try? await run()
    phone.relaunch()
    let result = try await run()
    phone.server.deliverLate()
    return result
  }

  func failure(_ run: () async throws -> Void) async -> LogMembership.Failure? {
    do {
      try await run()
      return nil
    } catch { return error as? LogMembership.Failure }
  }

  /// Someone else's log, and a code for it.
  func otherLog(
    on server: PretendLogServer
  ) async throws -> (owner: LogTestPhone, code: LogKeyCode) {
    let owner = LogTestPhone(server)
    let log = try await owner.membership.start(name: "Robin", nonce: owner.nonce)
    return (
      owner, LogKeyCode(key: log.key.key, invite: server.invite(to: log.log.logID))
    )
  }

  func isUnused(_ code: LogKeyCode, on server: PretendLogServer) -> Bool {
    code.invite.map { server.state.invites[$0.serverCode]?.consumedBy == nil } ?? false
  }

  // MARK: Start

  @Test func startsALog() async throws {
    let phone = LogTestPhone(server)
    let entered = try await phone.membership.start(name: " Robin ", nonce: phone.nonce)
    let logID = entered.log.logID
    #expect(server.calls == ["my_log_by_nonce", "start_log"])
    #expect(phone.key(of: logID) == entered.key.key.bytes)
    #expect(phone.key(of: logID, in: "iCloud") == entered.key.key.bytes)
    #expect(try await phone.requests.status(of: logID) == .owner)
    // Again, after a relaunch.
    let again = try await phone.membership.start(name: "Robin", nonce: phone.nonce)
    #expect(again == entered)
  }

  @Test func startNeverMakesASecondLog() async throws {
    let clean = LogTestPhone(PretendLogServer())
    _ = try await clean.membership.start(name: "Robin", nonce: clean.nonce)
    let all = interruptions(
      requests: clean.server.requests.count, keychainCalls: clean.keychainCalls)
    for interruption in all {
      let phone = LogTestPhone(PretendLogServer())
      let entered = try await twice(phone, interruption) {
        try await phone.membership.start(name: "Robin", nonce: phone.nonce)
      }
      let logs = phone.server.state.logs
      #expect(Array(logs.keys) == [entered.log.logID], "\(interruption)")
      #expect(logs.values.first?.members.count == 1, "\(interruption)")
      #expect(phone.key(of: entered.log.logID) == entered.key.key.bytes, "\(interruption)")
      #expect(entered.key.key.check == entered.log.keyCheck, "\(interruption)")
    }
  }

  @Test func startNeedsTheKeyOnThisPhone() async throws {
    let phone = LogTestPhone(server)
    // Not saved: the server never hears of the log.
    phone.fail(1, .refuse)
    let start = { _ = try await phone.membership.start(name: "Robin", nonce: phone.nonce) }
    #expect(await failure(start) == .keyNotSaved)
    #expect(server.calls == ["my_log_by_nonce"])
    phone.relaunch()

    let entered = try await phone.membership.start(name: "Robin", nonce: phone.nonce)
    let (logID, key) = (entered.log.logID, entered.key.key.bytes)
    for (local, cloud) in [(nil, nil), (Data(count: 32), nil), (nil, Data(count: 32))] {
      phone.keep(local, for: logID)
      phone.keep(cloud, for: logID, in: "iCloud")
      #expect(await failure(start) == .keyMissing)
    }
    phone.keep(nil, for: logID)
    phone.keep(key, for: logID, in: "iCloud")
    phone.relaunch()
    phone.fail(1, .refuse)
    phone.fail(2, .refuse)
    #expect(await failure(start) == .keyNotReadable)
    // From iCloud, but it can't be saved here.
    phone.relaunch()
    phone.fail(3, .refuse)
    #expect(await failure(start) == .keyNotSaved)
    phone.relaunch()
    #expect(await failure(start) == nil)
    #expect(phone.key(of: logID) == key)
    #expect(server.state.logs.count == 1)
  }

  @Test func startSaysWhatWentWrong() async throws {
    let phone = LogTestPhone(server)
    let start = { _ = try await phone.membership.start(name: "Robin", nonce: phone.nonce) }
    #expect(
      await failure { _ = try await phone.membership.start(name: " ", nonce: phone.nonce) }
        == .invalidName)
    #expect(server.requests.isEmpty)
    server.fail(1, .offline)
    #expect(await failure(start) == .request(.offline))
    let account = phone.account
    server.change { $0.withoutApple = [account] }
    #expect(await failure(start) == .request(.signedOut))
    server.change { $0.withoutApple = [] }
    // Refused, and nothing is there: the first reason counts.
    server.change { state in
      for _ in 0..<50 {
        let id = UUID()
        let owner = PretendLogServer.Member(user: account, caregiver: UUID(), nameBox: Data())
        state.logs[id] = .init(id: id, check: Data(count: 32), started: 0, members: [owner])
      }
    }
    #expect(await failure(start) == .request(.limitReached))
  }

  @Test func cancelledStaysCancelled() async throws {
    let phone = LogTestPhone(server)
    let requests = LogTestPhone.requests(server, account: phone.account) {
      throw CancellationError()
    }
    let membership = LogMembership(requests: requests, keychain: phone.keychain)
    await #expect(throws: CancellationError.self) {
      try await membership.start(name: "Robin", nonce: phone.nonce)
    }
  }

  // MARK: Take the key

  @Test func takesTheKeyFromACode() async throws {
    let (owner, code) = try await otherLog(on: server)
    let phone = LogTestPhone(server, account: owner.account)
    let (sent, before) = (server.calls.count, server.state)
    let entered = try await phone.membership.takeKey(from: code)
    #expect(entered.log.logID == code.key.logID)
    #expect(phone.key(of: code.key.logID) == code.key.bytes)
    #expect(server.calls.dropFirst(sent) == ["my_logs"])
    #expect(isUnused(code, on: server))
    #expect(server.state.phones == before.phones)
    #expect(server.state.logs[code.key.logID]?.members.count == 1)
  }

  @Test func takingTheKeyCanStopAnywhere() async throws {
    let clean = PretendLogServer()
    let first = try await otherLog(on: clean)
    let second = LogTestPhone(clean, account: first.owner.account)
    _ = try await second.membership.takeKey(from: first.code)
    for interruption in interruptions(requests: 1, keychainCalls: second.keychainCalls) {
      let server = PretendLogServer()
      let (owner, code) = try await otherLog(on: server)
      let phone = LogTestPhone(server, account: owner.account)
      _ = try await twice(phone, interruption) { try await phone.membership.takeKey(from: code) }
      #expect(phone.key(of: code.key.logID) == code.key.bytes, "\(interruption)")
      #expect(isUnused(code, on: server), "\(interruption)")
    }
  }

  @Test func whyAKeyIsntTaken() async throws {
    let (owner, code) = try await otherLog(on: server)
    let stranger = LogTestPhone(server)
    #expect(
      await failure { _ = try await stranger.membership.takeKey(from: code) } == .notInLog)
    #expect(stranger.key(of: code.key.logID) == nil)
    let phone = LogTestPhone(server, account: owner.account)
    let wrong = LogKeyCode(key: LogKey(logID: code.key.logID, bytes: Data(count: 32))!)
    #expect(
      await failure { _ = try await phone.membership.takeKey(from: wrong) } == .codeDoesNotFit)
    #expect(phone.key(of: code.key.logID) == nil)
    phone.fail(1, .refuse)
    #expect(await failure { _ = try await phone.membership.takeKey(from: code) } == .keyNotSaved)
  }

  // MARK: End

  @Test func endsAfterCatchingUp() async throws {
    let (owner, code) = try await otherLog(on: server)
    let logID = code.key.logID
    let sent = server.calls.count
    var caughtUp = 0
    let ending = try await owner.membership.end(logID) {
      #expect(server.state.logs[logID] != nil)
      caughtUp += 1
    }
    #expect(ending == .ended)
    #expect(server.calls.dropFirst(sent) == ["log_status", "logs", "log_status"])
    #expect(server.state.logs.isEmpty)
    let again = try await owner.membership.end(logID) { caughtUp += 1 }
    #expect(again == .alreadyGone)
    #expect(caughtUp == 1)
    #expect(owner.key(of: logID) == code.key.bytes)
  }

  @Test func nothingIsDeletedBeforeCatchingUp() async throws {
    let (owner, code) = try await otherLog(on: server)
    let logID = code.key.logID
    let end = {
      _ = try await owner.membership.end(logID) { throw LogRequestFailure.unavailable }
    }
    #expect(await failure(end) == .catchUpFailed)
    await #expect(throws: CancellationError.self) {
      try await owner.membership.end(logID) { throw CancellationError() }
    }
    let guest = LogTestPhone(server)
    _ = try await guest.membership.join(code, name: "Sage", nonce: guest.nonce)
    #expect(await failure { _ = try await guest.membership.end(logID) {} } == .notOwner)
    #expect(server.state.logs[logID] != nil)
    #expect(!server.calls.contains("logs"))
  }

  @Test func endFindsOutWhetherTheLogIsGone() async throws {
    for interruption in interruptions(requests: 3, keychainCalls: 1) {
      let server = PretendLogServer()
      let (owner, code) = try await otherLog(on: server)
      _ = try await twice(owner, interruption) {
        try await owner.membership.end(code.key.logID) {}
      }
      #expect(server.state.logs.isEmpty, "\(interruption)")
    }
  }

  @Test func whatEndSaysAboutALostOrRefusedDelete() async throws {
    let (owner, code) = try await otherLog(on: server)
    let logID = code.key.logID
    let end = { _ = try await owner.membership.end(logID) {} }
    server.fail(server.requests.count + 2, .offline)
    #expect(await failure(end) == .request(.offline))
    server.fail(server.requests.count + 3, .change { $0.with("status", "owner") })
    #expect(await failure(end) == .stillThere)
    #expect(server.state.logs[logID] == nil)

    let (second, other) = try await otherLog(on: server)
    server.fail(server.requests.count + 2, .loseAnswer)
    #expect(try await second.membership.end(other.key.logID) {} == .ended)
  }
}

extension PretendLogServer.Fault {
  /// Numbers of late arrivals count from what the server has seen so far.
  fileprivate func after(_ server: PretendLogServer) -> Self {
    guard case .late(let number) = self, number < .max else { return self }
    return .late(before: server.requests.count + number)
  }
}
