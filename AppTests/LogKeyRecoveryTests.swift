#if DEBUG
  import Core
  import Foundation
  import Testing

  /// A phone in a log without its key: it keeps saving, sends nothing and gets the key by a scan.
  @MainActor
  struct LogKeyRecoveryTests {
    @Test(arguments: [nil, Data(repeating: 9, count: 32)])
    func lostKeyComesBackByAScan(wrong: Data?) async throws {
      let server = PretendLogServer()
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      try await guest.join(owner)
      let log = try #require(guest.member).log
      let key = try #require(guest.phone.key(of: log))
      let theirs = try await owner.log()
      try await owner.sync()

      for place in ["phone", "iCloud"] { guest.phone.keep(wrong, for: log, in: place) }
      guest.launch()
      await guest.flow.refresh()
      let mine = try await guest.log(.diaper(.dirty))
      let before = try Data(contentsOf: guest.journalFile)
      let uploads = server.state.logs[log]?.uploads.count
      try? await guest.sync()
      #expect(server.state.logs[log]?.uploads.count == uploads)
      #expect(try Data(contentsOf: guest.journalFile) == before)
      #expect(guest.member?.log == log)

      let code = try await owner.inviteCode()
      let invite = try #require(try LogKeyCode(text: code).invite).serverCode
      await guest.flow.scan(code)
      #expect(server.state.invites[invite]?.consumedBy == nil)
      #expect(guest.flow.message == "The key is on this iPhone.")
      #expect(guest.phone.key(of: log) == key)
      try await guest.sync()
      try await owner.sync()
      #expect(try await owner.entries() == [theirs.id, mine.id])
      #expect(try await guest.entries() == [theirs.id, mine.id])
    }

    /// The key is there, but something only an update can read is in the log.
    @Test func scannedKeyPromisesNoSync() async throws {
      let server = PretendLogServer()
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      try await guest.join(owner)
      let log = try #require(guest.member).log
      for place in ["phone", "iCloud"] { guest.phone.keep(nil, for: log, in: place) }
      guest.launch()
      await guest.flow.refresh()
      let code = try await owner.inviteCode()
      server.store(Data([2]) + Data(count: 2_076), in: log)
      await guest.flow.scan(code)
      #expect(guest.flow.message == "The key is on this iPhone.")
      #expect(try await guest.sync().catchUpFailed)
    }

    /// Its journal lacks an entry from before its position, and its membership file is gone.
    @Test func restoredPhoneChecksTheKeyAndReadsFromTheStart() async throws {
      let server = PretendLogServer()
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      try await guest.join(owner)
      let log = try #require(owner.member).log
      let (mine, theirs) = (try await owner.log(), try await guest.log(.diaper(.dirty)))
      for phone in [owner, guest, owner] { try await phone.sync() }
      let lines = try String(contentsOf: owner.journalFile, encoding: .utf8)
        .split(separator: "\n").filter { !$0.lowercased().contains(theirs.id.uuidString.lowercased()) }
      try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: owner.journalFile)
      try CaregiverMembershipFile(
        directory: owner.directory, project: "test", userID: owner.phone.account
      ).clear()
      let uploads = server.boxes(in: log)

      owner.launch()
      let keys = ["phone", "iCloud"].map { ($0, owner.phone.key(of: log, in: $0)) }
      for (place, _) in keys { owner.phone.keep(nil, for: log, in: place) }
      await comeBack(owner)
      #expect(owner.member == nil)
      #expect(
        owner.flow.logReturn.problem == .keyMissing
          || owner.flow.offeredLogs.map(\.hasKey) == [false])
      #expect(try await owner.entries() == [mine.id])

      for (place, key) in keys { owner.phone.keep(key, for: log, in: place) }
      await comeBack(owner)
      #expect(owner.member?.log == log)
      #expect(try await owner.entries() == [mine.id, theirs.id])
      try await owner.sync()
      #expect(server.boxes(in: log) == uploads)
    }

    /// The same iPhone restored without its membership file, or a new one of the same account.
    enum Phone: CaseIterable { case restored, new }

    enum End: CaseIterable { case beforeRequest, afterRequest, beforeKeychain, afterKeychain }

    /// It ends at every request and every look into the Keychain, then starts over.
    @Test(arguments: Phone.allCases, End.allCases)
    func comesBackWhereverItStops(_ kind: Phone, _ end: End) async throws {
      for step in 1...12 {
        let server = PretendLogServer()
        let (owner, partner) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
        await owner.create()
        try await partner.join(owner)
        let log = try #require(owner.member).log
        try await owner.log()
        try await owner.sync()
        try await partner.log(.diaper(.dirty))
        try await partner.sync()
        let phone: EncryptedAppPhone
        switch kind {
        case .restored:
          phone = owner
          try CaregiverMembershipFile(
            directory: phone.directory, project: "test", userID: phone.phone.account
          ).clear()
          phone.phone.keep(nil, for: log)
        case .new:
          phone = EncryptedAppPhone(server, account: owner.phone.account)
          phone.phone.keep(owner.phone.key(of: log), for: log, in: "iCloud")
        }
        phone.launch()
        switch end {
        case .beforeRequest: phone.wire.end = (step, false)
        case .afterRequest: phone.wire.end = (step, true)
        case .beforeKeychain: phone.phone.fail(step, .endBefore)
        case .afterKeychain: phone.phone.fail(step, .endAfter)
        }
        await comeBack(phone)
        phone.launch()
        await comeBack(phone)
        #expect(phone.member?.log == log, "Step \(step)")
        for one in [phone, partner] { try await one.sync() }
        #expect(try await phone.entries() == partner.entries(), "Step \(step)")
        #expect(try await phone.journal.load().count == 2, "Step \(step)")
        #expect(server.state.logs[log]?.uploads.count == 2, "Step \(step)")
      }
    }

    private func comeBack(_ phone: EncryptedAppPhone) async {
      await phone.flow.refresh()
      if let log = phone.flow.offeredLogs.first(where: \.hasKey) { await phone.flow.useLog(log) }
      if phone.flow.logReturn.phase == .paused { await phone.flow.continueReturn() }
      if case .choice = phone.flow.page { await phone.flow.choose(.add) }
    }

    /// Someone new scans a code whose key belongs to another log, then one that is used up.
    @Test func unusableCodesUseUpNoInvite() async throws {
      let server = PretendLogServer()
      let (owner, other) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      await other.create()
      let guest = EncryptedAppPhone(server)
      let entry = try await guest.log()
      let before = try Data(contentsOf: guest.journalFile)
      let code = try LogKeyCode(text: try await owner.inviteCode())
      let invite = try #require(code.invite)
      let foreign = try LogKeyCode(text: try await other.inviteCode()).key
      await guest.scan(LogKeyCode(key: foreign, invite: invite).text)
      #expect(guest.member == nil && guest.flow.message == CaregiverFlow.codeMessage)
      #expect(server.state.invites[invite.serverCode]?.consumedBy == nil)

      server.change { $0.invites[invite.serverCode]?.consumedBy = UUID() }
      let invites = server.state.invites.mapValues(\.consumedBy)
      await guest.scan(code.text)
      #expect(guest.member == nil && guest.flow.message == CaregiverFlow.unusableInviteMessage)
      #expect(server.state.invites.mapValues(\.consumedBy) == invites)
      #expect(server.state.logs.values.allSatisfy { $0.members.count == 1 })
      #expect(try Data(contentsOf: guest.journalFile) == before)
      #expect(try await guest.entries() == [entry.id])
    }

    @Test func codeOfAnotherLogChangesNothing() async throws {
      let server = PretendLogServer()
      let (owner, other) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      await other.create()
      let log = try #require(owner.member).log
      let key = owner.phone.key(of: log)
      await owner.flow.scan(try await other.inviteCode())
      #expect(owner.member?.log == log && owner.phone.key(of: log) == key)
      #expect(server.state.logs.values.allSatisfy { $0.members.count == 1 })
    }
  }
#endif
