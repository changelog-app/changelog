#if DEBUG
  import Core
  import Foundation
  import Testing

  /// Starting, joining and leaving an encrypted log, as the app's screens do it.
  @MainActor
  struct CaregiverFlowTests {
    let server = PretendLogServer()

    func pair() async throws -> (owner: EncryptedAppPhone, guest: EncryptedAppPhone) {
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      try await guest.join(owner)
      return (owner, guest)
    }

    @Test func startAndJoinShareOneLog() async throws {
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      let early = try await guest.log()
      await owner.create()
      let entry = try await owner.log()
      try await owner.sync()
      try await guest.join(owner)
      try await guest.sync()
      try await owner.sync()
      #expect(try await owner.entries() == [early.id, entry.id])
      #expect(try await guest.entries() == [early.id, entry.id])
      #expect(owner.flow.roster?.map(\.displayName).sorted() == ["Robin", "Sage"])
      #expect(owner.flow.isOwner && !guest.flow.isOwner)
    }

    @Test(arguments: [true, false])
    func lostAnswerStartsOnlyOneLog(committed: Bool) async throws {
      let phone = EncryptedAppPhone(server)
      let lose: SharingWire.Hook = { throw URLError(.networkConnectionLost) }
      if committed { phone.wire.after["start_log"] = lose }
      if !committed { phone.wire.before["start_log"] = lose }
      await phone.create()
      #expect(server.state.logs.count == (committed ? 1 : 0))
      (phone.wire.before, phone.wire.after) = ([:], [:])
      phone.launch()
      await phone.flow.refresh()
      if phone.member == nil {
        phone.flow.startCreate()
        await phone.flow.submit(name: "Robin")
      }
      if case .choice = phone.flow.page { await phone.flow.choose(.add) }
      #expect(phone.member != nil && server.state.logs.count == 1)
    }

    @Test func lostJoinAnswerJoinsOnce() async throws {
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      let code = try await owner.inviteCode()
      guest.wire.after["join_log"] = { throw URLError(.networkConnectionLost) }
      await guest.scan(code)
      guest.wire.after = [:]
      guest.launch()
      await guest.scan(code)
      #expect(guest.member != nil || guest.flow.asksHistory || guest.flow.pendingReturn != nil)
      #expect(server.state.logs.values.first?.members.count == 2)
    }

    @Test(arguments: [true, false])
    func lostExitAnswerIsLookedUp(committed: Bool) async throws {
      let (_, guest) = try await pair()
      let enrollment = try #require(guest.flow.enrollment)
      let entry = try await guest.log()
      let lose: SharingWire.Hook = { throw URLError(.networkConnectionLost) }
      if committed { guest.wire.after["members"] = lose }
      if !committed { guest.wire.before["members"] = lose }
      await guest.flow.confirm(.leave, enrollment: enrollment)
      let members = server.state.logs.values.first?.members.count
      #expect((guest.member == nil) == (members == 1))
      #expect(try await guest.entries() == [entry.id])
    }

    @Test func removedPhoneStopsAndKeepsItsEntries() async throws {
      let (owner, guest) = try await pair()
      let entry = try await owner.log()
      try await owner.sync()
      try await guest.sync()
      let target = try #require(owner.flow.roster?.compactMap(\.removalTarget).first)
      await owner.flow.confirm(.remove(target), enrollment: try #require(owner.flow.enrollment))
      #expect(
        owner.flow.message == "Sage keeps what’s already on their iPhones and gets nothing new. "
          + "For a new key, end sharing and share again.")
      await guest.flow.refresh()
      #expect(guest.member == nil && guest.flow.sharingEnded)
      #expect(try await guest.entries() == [entry.id])
      // A stale question removes nobody.
      await owner.flow.confirm(.remove(target), enrollment: try #require(owner.flow.enrollment))
      #expect(server.state.logs.values.first?.members.count == 1)
    }

    @Test func offlineLaunchKeepsSharing() async throws {
      let (_, guest) = try await pair()
      let member = guest.member
      for call in ["log_status", "my_log_by_nonce", "log_people"] {
        guest.wire.before[call] = { throw URLError(.notConnectedToInternet) }
      }
      guest.launch()
      await guest.flow.refresh()
      #expect(guest.member == member && guest.flow.membershipFailure != nil)
      guest.wire.before = [:]
      await guest.flow.checkMembership()
      #expect(guest.flow.membershipFailure == nil && guest.flow.roster?.count == 2)
    }

    @Test func otherAccountSeesNoMembership() async throws {
      let owner = EncryptedAppPhone(server)
      await owner.create()
      owner.wire.account = UUID()
      owner.launch()
      await owner.flow.refresh()
      #expect(owner.member == nil && owner.flow.offeredLogs.isEmpty)
    }

    /// An entry saved right at launch is signed, so it never looks like an older version's.
    @Test func saveBeforeSharingIsBackIsSigned() async throws {
      let phone = EncryptedAppPhone(server)
      await phone.create()
      phone.launch()
      let store = QuickLogStore(journal: phone.journal, publisher: .discarding)
      store.sharing = phone.flow
      await store.refresh()
      #expect(phone.member == nil)
      #expect(await store.save(.diaper(.wet)))
      #expect(try await phone.journal.load().map(\.by) == [phone.flow.savedAuthor])
      await phone.flow.refresh()
      #expect(phone.member != nil && !phone.flow.asksHistory)
    }
  }
#endif
