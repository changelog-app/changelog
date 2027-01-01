#if DEBUG
  import Core
  import Foundation
  import Testing

  /// A log with its owner Robin and the partner Sage, and a new iPhone of one of them without the
  /// key. iCloud brings nothing unless a test puts it there.
  @MainActor
  struct KeylessPhone {
    let server = PretendLogServer()
    let owner: EncryptedAppPhone
    let partner: EncryptedAppPhone
    let phone: EncryptedAppPhone
    let log: UUID
    let key: Data

    init(ownersPhone: Bool = true) async throws {
      (owner, partner) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      try await partner.join(owner)
      try await owner.log()
      for one in [owner, partner] { try await one.sync() }
      let old = ownersPhone ? owner : partner
      log = try #require(owner.member).log
      key = try #require(owner.phone.key(of: log))
      phone = EncryptedAppPhone(server, account: old.phone.account)
      await phone.flow.refresh()
    }

    func wait() throws -> KeyWait {
      if let log = phone.flow.sharingKeyWait ?? phone.flow.logReturn.waiting { return log }
      let offered = try #require(phone.flow.offeredLogs.first { $0.id == log })
      return try #require(phone.flow.keyWait(for: offered))
    }

    /// The return was chosen, and the key went away before the phone was registered.
    func choose() async throws {
      phone.phone.keep(key, for: log)
      await phone.flow.lookForKey()
      phone.phone.keep(nil, for: log)
      await phone.flow.useLog(try #require(phone.flow.offeredLogs.first))
      #expect(phone.flow.waitsForKey && !phone.flow.logReturn.accepted)
    }

    func loseKey(on phone: EncryptedAppPhone) {
      for place in ["phone", "iCloud"] { phone.phone.keep(nil, for: log, in: place) }
    }

    func invite() async throws -> String { try await owner.inviteCode() }

    func partnersCode() throws -> String {
      partner.flow.showKeyCode()
      return try #require(partner.flow.keyCode)
    }
  }

  @MainActor
  struct NewPhoneKeyTests {
    enum Look: CaseIterable { case page, foreground, launch }

    /// Nobody chose the log yet, so a key that arrives is only offered.
    @Test(arguments: Look.allCases, ["phone", "iCloud"])
    func lateKeyIsOffered(_ look: Look, _ place: String) async throws {
      let all = try await KeylessPhone()
      let (phone, calls) = (all.phone, all.server.calls.count)
      #expect(phone.flow.offeredLogs.map(\.key) == [.missing])
      #expect(phone.flow.otherCaregivers(in: try all.wait()) == 1)
      for _ in 0..<3 { await phone.flow.lookForKey() }
      #expect(phone.flow.offeredLogs.map(\.key) == [.missing] && phone.flow.logReturn.event == nil)

      phone.phone.keep(all.key, for: all.log, in: place)
      switch look {
      case .page:
        await phone.flow.lookForKey()
        #expect(all.server.calls.count == calls)
        let event = try #require(phone.flow.logReturn.event)
        #expect(event.message.hasPrefix("The key is on this iPhone."))
        await phone.flow.lookForKey()
        #expect(phone.flow.logReturn.event == event)
      case .foreground: await phone.flow.refresh()
      case .launch:
        phone.launch()
        await phone.flow.refresh()
      }
      let offered = try #require(phone.flow.offeredLogs.first)
      #expect(offered.hasKey && offered.others == ["Sage"] && phone.member == nil)
      await phone.flow.useLog(offered)
      #expect(phone.member?.log == all.log)
    }

    @Test(arguments: ["phone", "iCloud"])
    func wrongKeyIsNoKey(_ place: String) async throws {
      let all = try await KeylessPhone()
      all.phone.phone.keep(Data(repeating: 9, count: 32), for: all.log, in: place)
      await all.phone.flow.lookForKey()
      #expect(all.phone.flow.offeredLogs.map(\.key) == [.missing])
      await all.phone.flow.scan(try all.partnersCode(), for: try all.wait())
      #expect(all.phone.member?.log == all.log)
      #expect(all.phone.phone.key(of: all.log) == all.key)
      #expect(all.phone.phone.key(of: all.log, in: "iCloud") == all.key)
    }

    /// Before the first unlock nobody can tell. That's neither found nor missing.
    @Test func lockedKeychainSaysNothing() async throws {
      let all = try await KeylessPhone()
      let (flow, phone) = (all.phone.flow, all.phone.phone)
      phone.keep(all.key, for: all.log)
      phone.lock()
      await flow.lookForKey()
      #expect(flow.offeredLogs.map(\.key) == [.unreadable] && flow.logReturn.event == nil)
      phone.lock(false)
      await flow.lookForKey()
      #expect(flow.offeredLogs.map(\.key) == [.here])
    }

    @Test(arguments: [true, false])
    func lockedKeychainHoldsAChosenReturn(_ arrives: Bool) async throws {
      let all = try await KeylessPhone()
      try await all.choose()
      let flow = all.phone.flow
      if arrives { all.phone.phone.keep(all.key, for: all.log) }
      all.phone.phone.lock()
      await flow.refresh()
      await flow.lookForKey()
      #expect(flow.logReturn.problem == .keyNotReadable && flow.waitsForKey)
      all.phone.phone.lock(false)
      await flow.lookForKey()
      #expect((all.phone.member != nil) == arrives)
      #expect(flow.waitsForKey != arrives)
      if !arrives { #expect(flow.logReturn.problem == .keyMissing) }
    }

    /// The same person with the same name and role, and the invite stays unused.
    @Test(arguments: [true, false], [true, false])
    func codeBringsTheSamePersonBack(byInvite: Bool, ownersPhone: Bool) async throws {
      let all = try await KeylessPhone(ownersPhone: ownersPhone)
      let old = ownersPhone ? all.owner : all.partner
      let code = byInvite ? try await all.invite() : try all.partnersCode()
      await all.phone.flow.scan(code, for: try all.wait())
      #expect(all.phone.member?.join == old.member?.join && all.phone.member != nil)
      #expect(all.phone.flow.isOwner == ownersPhone)
      let name = all.phone.flow.roster?.first(where: \.isSelf)?.displayName
      #expect(name == (ownersPhone ? "Robin" : "Sage"))
      #expect(all.server.state.logs[all.log]?.members.count == 2)
      // Only Sage's own, from the start.
      #expect(all.server.state.invites.values.filter { $0.consumedBy != nil }.count == 1)
      #expect(try await all.phone.entries() == old.entries())
    }

    @Test(arguments: [JoinChoice.add, .archive])
    func entriesFromMeanwhileAreAskedAbout(_ choice: JoinChoice) async throws {
      let all = try await KeylessPhone()
      let mine = try await all.phone.log()
      await all.phone.flow.scan(try all.partnersCode(), for: try all.wait())
      guard case .choice(let summary) = all.phone.flow.page else {
        Issue.record("Not asked")
        return
      }
      #expect(summary.count == 1)
      await all.phone.flow.choose(choice)
      try await all.phone.sync()
      #expect(all.server.boxes(in: all.log).count == (choice == .add ? 2 : 1))
      #expect(try await all.phone.entries().contains(mine.id) == (choice == .add))
    }

    /// Chosen before the phone was registered: the choice outlives the app.
    @Test(arguments: [true, false])
    func chosenReturnGoesOnByItself(relaunch: Bool) async throws {
      let all = try await KeylessPhone()
      try await all.choose()
      if relaunch {
        all.phone.launch()
        await all.phone.flow.refresh()
      }
      let flow = all.phone.flow
      #expect(flow.waitsForKey && flow.pendingReturn != nil)
      #expect(flow.otherCaregivers(in: try all.wait()) == 1)
      #expect(!all.server.calls.contains("return_to_log"))
      all.phone.phone.keep(all.key, for: all.log, in: "iCloud")
      await flow.lookForKey()
      #expect(all.phone.member?.log == all.log)
      #expect(all.server.calls.filter { $0 == "return_to_log" }.count == 1)
    }

    /// Removed from the log while it waited.
    @Test func chosenReturnEndsWithTheMembership() async throws {
      let all = try await KeylessPhone(ownersPhone: false)
      try await all.choose()
      all.server.remove(all.phone.phone.account, from: all.log)
      all.phone.launch()
      await all.phone.flow.refresh()
      #expect(all.phone.flow.pendingReturn == nil && all.phone.flow.offeredLogs.isEmpty)
      #expect(!all.server.calls.contains("return_to_log"))
    }

    @Test(arguments: [true, false])
    func lostKeyComesBackWhileSharing(byCode: Bool) async throws {
      let all = try await KeylessPhone()
      let flow = all.partner.flow
      all.loseKey(on: all.partner)
      let mine = try await all.partner.log(.diaper(.dirty))
      await flow.lookForKey()
      #expect(flow.message == nil)
      if byCode {
        all.owner.flow.showKeyCode()
        let code = try #require(all.owner.flow.keyCode)
        await flow.scan(code, for: try #require(flow.sharingKeyWait))
      } else {
        all.partner.phone.keep(all.key, for: all.log, in: "iCloud")
        await flow.lookForKey()
      }
      #expect(flow.message == "The key is on this iPhone.")
      for one in [all.partner, all.owner] { try await one.sync() }
      #expect(try await all.owner.entries().contains(mine.id))
    }

    /// Its copy in iCloud is gone, like after turning iCloud Keychain off. The phone keeps its own.
    @Test func keyGoneFromICloudStaysHere() async throws {
      let all = try await KeylessPhone()
      all.partner.phone.keep(nil, for: all.log, in: "iCloud")
      all.partner.launch()
      await all.partner.flow.refresh()
      try await all.partner.sync()
      #expect(all.partner.phone.key(of: all.log) == all.key)
    }

    enum BadCode: CaseIterable { case otherLog, damaged, old }

    @Test(arguments: BadCode.allCases)
    func otherCodeChangesNothing(_ bad: BadCode) async throws {
      let all = try await KeylessPhone()
      let (other, flow) = (LogKey(), all.phone.flow)
      let wait = try all.wait()
      let text =
        switch bad {
        case .otherLog: LogKeyCode(key: other).text
        case .damaged: String(try all.partnersCode().dropLast())
        case .old: String(repeating: "A", count: 32)
        }
      let calls = all.server.calls.count
      await flow.scan(text, for: wait)
      #expect(flow.logReturn.notice?.log == all.log && flow.logReturn.notice?.text != nil)
      #expect(flow.logReturn.event?.message == flow.logReturn.notice?.text)
      #expect(flow.offeredLogs.map(\.key) == [.missing])
      if case .home = flow.page {} else { Issue.record("The page changed") }
      #expect(all.phone.phone.key(of: other.logID) == nil && all.server.calls.count == calls)
      await flow.scan(try all.partnersCode(), for: wait)
      #expect(all.phone.member?.log == all.log && flow.logReturn.notice == nil)
    }

    @Test func refusedSaveChangesNothing() async throws {
      let all = try await KeylessPhone()
      let wait = try all.wait()
      all.phone.phone.lock()
      await all.phone.flow.scan(try all.partnersCode(), for: wait)
      #expect(all.phone.flow.logReturn.notice?.text.contains("Couldn’t save the key") == true)
      #expect(all.phone.flow.pendingReturn == nil && all.phone.member == nil)
    }

    /// The account is in two logs. A code brings the one it was scanned for and no other.
    @Test func twoLogsKeepTheirOwnKeys() async throws {
      let all = try await KeylessPhone()
      let other = EncryptedAppPhone(all.server)
      await other.create(name: "Alex")
      let second = try #require(other.member).log
      let code = try LogKeyCode(text: try await other.inviteCode())
      let account = all.phone.phone.account
      // From another phone of this account.
      let old = EncryptedAppPhone(all.server, account: account)
      _ = try await old.phone.membership.join(code, name: "Robin", nonce: UUID())
      await all.phone.flow.refresh()
      let flow = all.phone.flow
      #expect(flow.offeredLogs.count == 2 && flow.offeredLogs.allSatisfy { $0.key == .missing })
      other.flow.showKeyCode()
      let text = try #require(other.flow.keyCode)
      await flow.scan(text, for: try all.wait())
      #expect(flow.logReturn.notice?.log == all.log)
      #expect(all.phone.phone.key(of: second) == nil)
      let offered = try #require(flow.offeredLogs.first { $0.id == second })
      await flow.scan(text, for: try #require(flow.keyWait(for: offered)))
      #expect(all.phone.member?.log == second)
      #expect(all.phone.phone.key(of: all.log) == nil)
    }

    /// The scanner was open when the key came, or when the account went.
    @Test func lateScansAreDropped() async throws {
      let all = try await KeylessPhone()
      let (flow, wait) = (all.phone.flow, try all.wait())
      let code = try all.partnersCode()
      all.phone.wire.account = nil
      await flow.scan(code, for: wait)
      await flow.lookForKey()
      all.phone.wire.account = UUID()
      await flow.scan(code, for: wait)
      await flow.lookForKey()
      #expect(all.phone.phone.key(of: all.log) == nil && flow.pendingReturn == nil)

      all.phone.wire.account = all.phone.phone.account
      await flow.refresh()
      all.phone.phone.keep(all.key, for: all.log)
      await flow.lookForKey()
      await flow.scan(code, for: wait)
      #expect(flow.offeredLogs.map(\.key) == [.here] && all.phone.member == nil)
      #expect(flow.message == nil && flow.logReturn.notice == nil)
    }

    /// Sign-out stops a return that the key had just started.
    @Test func signingOutWinsOverALateKey() async throws {
      let all = try await KeylessPhone()
      try await all.choose()
      all.phone.phone.keep(all.key, for: all.log)
      let phone = all.phone
      phone.wire.before["uploads"] = { phone.wire.account = nil }
      await phone.flow.lookForKey()
      #expect(phone.member == nil && phone.flow.record == nil)
      let calls = all.server.calls.count
      await phone.flow.lookForKey()
      #expect(all.server.calls.count == calls)
    }

    @Test func forgottenReturnStaysForgotten() async throws {
      let all = try await KeylessPhone()
      try await all.choose()
      await all.phone.flow.cancelReturn()
      all.phone.phone.keep(all.key, for: all.log)
      await all.phone.flow.lookForKey()
      #expect(all.phone.member == nil && all.phone.flow.pendingReturn == nil)
    }
  }
#endif
