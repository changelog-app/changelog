#if DEBUG
  import Core
  import Foundation
  import Testing

  /// End sharing deletes the log on the server. Nobody may lose an entry by it.
  @MainActor
  struct EncryptedEndTests {
    let server = PretendLogServer()

    private func pair() async throws -> (owner: EncryptedAppPhone, guest: EncryptedAppPhone) {
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      try await guest.join(owner)
      return (owner, guest)
    }

    private func end(_ phone: EncryptedAppPhone) async throws {
      await phone.flow.confirm(.end, enrollment: try #require(phone.flow.enrollment))
    }

    /// The owner's phone loads what it lacks first. The other phone hears of it whenever it opens.
    @Test(arguments: [true, false])
    func endLoadsThenDeletes(guestRestarts: Bool) async throws {
      let (owner, guest) = try await pair()
      let theirs = try await guest.log()
      try await guest.sync()
      let unsent = try await guest.log(.diaper(.dirty))
      try await end(owner)
      #expect(server.state.logs.isEmpty)
      #expect(owner.member == nil && owner.flow.sharingEnded)
      #expect(try await owner.entries() == [theirs.id])

      if guestRestarts { guest.launch() }
      await guest.flow.refresh()
      #expect(guest.member == nil && guest.flow.sharingEnded)
      #expect(try await guest.entries() == [theirs.id, unsent.id])

      // Shared again, the entry that never left comes along.
      await owner.create()
      try await guest.join(owner)
      try await guest.sync()
      try await owner.sync()
      #expect(try await owner.entries() == [theirs.id, unsent.id])
      for entry in [theirs, unsent] {
        #expect(await owner.author(of: entry.id) == "Sage")
        #expect(await guest.author(of: entry.id) == "you")
      }
    }

    /// The other app is on screen and hears of it at its next pass.
    @Test func openAppNoticesAndKeepsWhatItHas() async throws {
      let (owner, guest) = try await pair()
      let member = try #require(guest.member)
      await guest.live.start(flow: guest.flow, member: member)
      #expect(guest.live.ready)
      try await end(owner)
      let unsent = try await guest.log()
      guest.live.localSave()
      let limit = ContinuousClock.now + .seconds(30)
      while !guest.flow.sharingEnded, ContinuousClock.now < limit {
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(guest.flow.sharingEnded && guest.member == nil)
      #expect(try await guest.entries() == [unsent.id])
      await guest.live.stop()
    }

    @Test func weeksLaterAnotherLogIsThere() async throws {
      let (owner, guest) = try await pair()
      let unsent = try await guest.log()
      try await end(owner)
      await owner.create()
      server.change { $0.clock = $0.now + 42 * 86_400_000_000 }
      guest.launch()
      await guest.flow.refresh()
      #expect(guest.flow.sharingEnded && guest.member == nil && guest.flow.offeredLogs.isEmpty)
      #expect(try await guest.entries() == [unsent.id])
      #expect(server.state.logs.values.flatMap(\.uploads).isEmpty)
    }

    /// The log ends while the other phone's upload is on its way, or right after it arrived.
    @Test(arguments: [true, false])
    func endDuringAnUploadLosesNothing(arrives: Bool) async throws {
      let (owner, guest) = try await pair()
      let entry = try await guest.log()
      let ends: SharingWire.Hook = { try await end(owner) }
      if arrives { guest.wire.after["add_upload"] = ends }
      if !arrives { guest.wire.before["add_upload"] = ends }
      _ = try? await guest.sync()
      (guest.wire.before, guest.wire.after) = ([:], [:])
      #expect(server.state.logs.isEmpty && owner.flow.sharingEnded)
      await guest.flow.refresh()
      #expect(guest.flow.sharingEnded)
      #expect(try await guest.entries() == [entry.id])
      #expect(try await owner.entries() == (arrives ? [entry.id] : []))

      await owner.create()
      try await guest.join(owner)
      for phone in [guest, owner] { try await phone.sync() }
      #expect(try await owner.entries() == [entry.id])
      #expect(try await owner.journal.load().count == 1)
    }

    /// Ending only loads. What this phone hasn't sent stays here.
    @Test func endSendsNothing() async throws {
      let (owner, _) = try await pair()
      let unsent = try await owner.log()
      try await owner.journal.changeBirthDetails(.sex(.female))
      let count = server.calls.count
      try await end(owner)
      #expect(!server.calls.dropFirst(count).contains("add_upload"))
      #expect(server.state.logs.isEmpty)
      #expect(try await owner.entries() == [unsent.id])
      #expect(try await owner.journal.birthDetails().details.values.sex == .female)
    }

    @Test func nothingIsDeletedWithoutTheKey() async throws {
      let (owner, guest) = try await pair()
      try await guest.log()
      try await guest.sync()
      let log = try #require(owner.member).log
      for place in ["phone", "iCloud"] { owner.phone.keep(nil, for: log, in: place) }
      try await end(owner)
      #expect(server.state.logs[log]?.uploads.count == 1 && owner.member != nil)
      #expect(
        owner.flow.message
          == "Couldn’t load what’s new in the log, so nothing was deleted. Try again.")
    }

    @Test func nothingIsDeletedWhenLoadingFails() async throws {
      let (owner, guest) = try await pair()
      try await guest.log()
      try await guest.sync()
      owner.wire.before["uploads"] = { throw URLError(.notConnectedToInternet) }
      try await end(owner)
      #expect(server.state.logs.count == 1 && owner.member != nil)
      #expect(
        owner.flow.message
          == "Couldn’t load what’s new in the log, so nothing was deleted. Try again.")
    }

    @Test(arguments: [true, false])
    func lostAnswerIsLookedUp(committed: Bool) async throws {
      let (owner, _) = try await pair()
      let lose: SharingWire.Hook = { throw URLError(.networkConnectionLost) }
      if committed { owner.wire.after["logs"] = lose } else { owner.wire.before["logs"] = lose }
      try await end(owner)
      #expect(server.state.logs.isEmpty == committed)
      #expect((owner.member == nil) == committed)
      if !committed { #expect(owner.flow.message == "Sharing is still on. Try again.") }
    }
  }
#endif
