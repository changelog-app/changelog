#if DEBUG
  import Core
  import Foundation
  import Testing

  /// One pass of the running app against everything the network can do to it.
  @MainActor
  struct EncryptedPassTests {
    let server = PretendLogServer()

    private func pair() async throws -> (owner: EncryptedAppPhone, guest: EncryptedAppPhone) {
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      try await guest.join(owner)
      return (owner, guest)
    }

    enum Trouble: CaseIterable { case offline, loseAnswer, late }

    /// Every request of a pass fails once. After a restart both phones hold both entries, and the
    /// server holds each once.
    @Test(arguments: Trouble.allCases, 1...6)
    func everyRequestCanFail(_ trouble: Trouble, number: Int) async throws {
      let (owner, guest) = try await pair()
      let theirs = try await guest.log(.diaper(.dirty))
      try await guest.sync()
      let mine = try await owner.log()
      let request = server.requests.count + number
      switch trouble {
      case .offline: server.fail(request, .offline)
      case .loseAnswer: server.fail(request, .loseAnswer)
      case .late: server.fail(request, .late(before: request + 2))
      }
      try? await owner.sync()
      owner.launch()
      await owner.flow.refresh()
      server.deliverLate()
      for _ in 0..<2 {
        try? await owner.sync()
        try? await guest.sync()
      }
      #expect(try await owner.entries() == [mine.id, theirs.id])
      #expect(try await guest.entries() == [mine.id, theirs.id])
      #expect(server.state.logs.values.first?.uploads.count == 2)
    }

    /// Keep what can be read before and after a box that can't, and go on.
    @Test func damagedBoxStopsNothing() async throws {
      let (owner, guest) = try await pair()
      let log = try #require(owner.member).log
      let first = try await owner.log()
      try await owner.sync()
      _ = server.store(Data([1]) + Data(repeating: 7, count: 301), in: log)
      let second = try await owner.log(.diaper(.dirty))
      try await owner.sync()
      try await guest.sync()
      #expect(try await guest.entries() == [first.id, second.id])
      let later = try await guest.log()
      try await guest.sync()
      try await owner.sync()
      #expect(try await owner.entries() == [first.id, second.id, later.id])
      guest.launch()
      await guest.flow.refresh()
      try await guest.sync()
      #expect(try await guest.journal.load().count == 3)
      #expect(try await report(guest).unreadableCount == 1)
    }

    private func report(_ phone: EncryptedAppPhone) async throws -> SyncDiagnostics {
      let member = try #require(phone.member)
      return try #require(
        try await phone.journal.sharingHistory(member.scope, enrollment: member.join))
    }

    /// A box only the next version can open: keep what came before it and wait for the update.
    @Test func newerBoxWaitsForTheUpdate() async throws {
      let (owner, guest) = try await pair()
      let first = try await owner.log()
      try await owner.sync()
      let log = try #require(owner.member).log
      _ = server.store(Data([2]) + Data(repeating: 7, count: 301), in: log)
      for _ in 1...2 {
        #expect((try? await guest.sync())?.catchUpFailed != false)
        #expect(try await guest.entries() == [first.id])
        #expect(try await report(guest).unreadableCount == 0)
        guest.launch()
        await guest.flow.refresh()
      }
      #expect(guest.member != nil)
    }

    /// Two edits of one entry, in both orders: both phones end with the same log.
    @Test(arguments: [true, false])
    func bothEditOneEntry(ownerFirst: Bool) async throws {
      let (owner, guest) = try await pair()
      let entry = try await owner.log()
      try await owner.sync()
      try await guest.sync()
      let edits: [(EncryptedAppPhone, DiaperKind)] = [(owner, .dirty), (guest, .mixed)]
      for (phone, kind) in edits {
        try await phone.log(
          .correction(
            entryID: entry.id, replacement: .diaper(date: entry.date, kind: kind)))
      }
      for phone in ownerFirst ? [owner, guest, owner] : [guest, owner, guest] {
        try await phone.sync()
      }
      #expect(try await owner.entries() == guest.entries())
      #expect(try await owner.entries().count == 3)
    }
  }
#endif
