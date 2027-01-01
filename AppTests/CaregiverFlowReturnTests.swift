#if DEBUG
  import Core
  import Foundation
  import Testing

  /// Back in a log of this account without a code: after signing in, or on another iPhone.
  @MainActor
  struct CaregiverFlowReturnTests {
    let server = PretendLogServer()

    private func owner() async throws -> EncryptedAppPhone {
      let owner = EncryptedAppPhone(server)
      await owner.create()
      try await owner.log()
      try await owner.sync()
      return owner
    }

    /// Another iPhone of the same account. The key comes along only through iCloud Keychain.
    private func second(_ owner: EncryptedAppPhone, key: Bool = true) throws -> EncryptedAppPhone {
      let phone = EncryptedAppPhone(server, account: owner.phone.account)
      let log = try #require(owner.member).log
      if key { phone.phone.keep(owner.phone.key(of: log), for: log) }
      return phone
    }

    @Test func secondPhoneLoadsTheLog() async throws {
      let owner = try await owner()
      let phone = try second(owner)
      await phone.flow.refresh()
      let log = try #require(phone.flow.offeredLogs.first)
      #expect(log.hasKey)
      await phone.flow.useLog(log)
      #expect(phone.member?.log == log.id && phone.flow.isOwner)
      #expect(try await phone.entries() == owner.entries())
    }

    @Test func entriesTheLogLacksAreAskedAbout() async throws {
      let owner = try await owner()
      let phone = try second(owner)
      let here = try await phone.log()
      await phone.flow.refresh()
      await phone.flow.useLog(try #require(phone.flow.offeredLogs.first))
      guard case .choice(let summary) = phone.flow.page else {
        Issue.record("Not asked")
        return
      }
      #expect(summary.count == 1 && phone.member == nil)
      await phone.flow.choose(.archive)
      try await phone.sync()
      #expect(server.state.logs.values.first?.uploads.count == 1)
      #expect(try await !phone.entries().contains(here.id))
    }

    /// Without the key the phone says so, and a code from another iPhone opens the log.
    @Test func codeBringsTheKey() async throws {
      let owner = try await owner()
      let phone = try second(owner, key: false)
      await phone.flow.refresh()
      let log = try #require(phone.flow.offeredLogs.first)
      #expect(!log.hasKey && log.others.isEmpty)
      await phone.flow.useLog(log)
      #expect(phone.member == nil)
      await phone.flow.scan(try await owner.inviteCode())
      if phone.member == nil { await phone.flow.useLog(try #require(phone.flow.offeredLogs.first)) }
      #expect(phone.member?.log == log.id)
      #expect(try await phone.entries() == owner.entries())
    }

    @Test func interruptedReturnGoesOnAfterARestart() async throws {
      let owner = try await owner()
      let phone = try second(owner)
      await phone.flow.refresh()
      phone.wire.before["uploads"] = { throw URLError(.notConnectedToInternet) }
      await phone.flow.useLog(try #require(phone.flow.offeredLogs.first))
      #expect(phone.member == nil && phone.flow.pendingReturn != nil)
      phone.wire.before = [:]
      phone.launch()
      await phone.flow.refresh()
      if phone.member == nil { await phone.flow.continueReturn() }
      #expect(phone.member != nil)
      #expect(try await phone.entries() == owner.entries())
    }

    /// The timer goes on after a lost connection. An answer nobody understands waits for a tap.
    @Test(arguments: [LogRequestFailure.offline, .limitReached, .invalidAnswer])
    func timerRetriesOnlyWhatTimeEnds(_ failure: LogRequestFailure) async throws {
      let phone = try second(try await owner())
      await phone.flow.refresh()
      phone.wire.before["uploads"] = { throw failure }
      await phone.flow.useLog(try #require(phone.flow.offeredLogs.first))
      #expect(phone.flow.logReturn.phase == .paused && phone.flow.logReturn.accepted)
      #expect(phone.flow.returnRetryDelay == .seconds(failure == .limitReached ? 60 : 10))
      phone.wire.before = [:]
      let calls = server.calls.count
      await phone.flow.retryReturn()
      await phone.flow.checkMembershipByTimer()
      #expect((phone.member != nil) == (failure != .invalidAnswer))
      #expect((server.calls.count > calls) == (failure != .invalidAnswer))
      if phone.member == nil { await phone.flow.continueReturn() }
      #expect(phone.member != nil)
    }

    /// Time brings back no key. Nothing is asked until someone scans or taps.
    @Test(arguments: [nil, Data(repeating: 9, count: 32)])
    func timerWaitsWithoutTheKey(wrong: Data?) async throws {
      let phone = try second(try await owner())
      await phone.flow.refresh()
      let log = try #require(phone.flow.offeredLogs.first)
      let key = phone.phone.key(of: log.id)
      phone.wire.before["log_status"] = { [phone = phone.phone] in phone.keep(wrong, for: log.id) }
      await phone.flow.useLog(log)
      #expect(phone.flow.logReturn.accepted && phone.flow.logReturn.problem == .keyMissing)
      phone.wire.before = [:]
      let calls = server.calls.count
      await phone.flow.retryReturn()
      #expect(server.calls.count == calls && phone.member == nil)
      phone.phone.keep(key, for: log.id)
      await phone.flow.continueReturn()
      #expect(phone.member?.log == log.id)
    }
  }
#endif
