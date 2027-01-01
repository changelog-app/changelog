#if DEBUG
  import Core
  import Foundation
  import Testing

  extension CaregiverFlowTests {
    private var unreachable: SharingWire.Hook { { throw URLError(.networkConnectionLost) } }

    /// Someone with entries of their own, at the question after the code.
    private func asked() async throws -> (owner: EncryptedAppPhone, guest: EncryptedAppPhone) {
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      try await guest.log(.bottle(amount: nil))
      await guest.scan(try await owner.inviteCode())
      return (owner, guest)
    }

    private func shown(_ phone: EncryptedAppPhone) throws -> JoinSummary {
      guard case .choice(let summary) = phone.flow.page else {
        throw MembershipError.unavailable
      }
      return summary
    }

    @Test(arguments: [JoinChoice.add, .archive])
    func interruptedFetchResumesOnlyTheConfirmedChoice(_ choice: JoinChoice) async throws {
      let (_, guest) = try await asked()
      let before = try await guest.entries()
      guest.wire.before["uploads"] = unreachable
      await guest.flow.choose(choice)
      #expect(guest.member == nil && guest.flow.logReturn.phase == .paused)
      #expect(try await guest.entries() == before)
      guest.wire.before = [:]

      guest.launch()
      await guest.flow.refresh()
      let member = try #require(guest.member)
      #expect(try await guest.entries() == (choice == .add ? before : []))
      if choice == .archive {
        let archived = try await guest.journal.archivedEvents(logID: member.join)
        #expect(Set(archived.map(\.id)) == before)
      }
    }

    enum HistoryChange: CaseIterable { case beforeChoice, duringFetch, beforeRelaunch, datesOnly }

    @Test(arguments: HistoryChange.allCases, [JoinChoice.add, .archive])
    func changedHistoryNeedsANewChoice(
      _ change: HistoryChange, _ choice: JoinChoice
    ) async throws {
      let (_, guest) = try await asked()
      let original = try shown(guest)
      let addEntry: SharingWire.Hook = {
        try await guest.journal.append(.init(kind: .diaper(.wet)))
      }
      switch change {
      case .beforeChoice:
        try await addEntry()
        await guest.flow.choose(choice)
      case .duringFetch:
        guest.wire.before["uploads"] = addEntry
        await guest.flow.choose(choice)
      case .beforeRelaunch, .datesOnly:
        guest.wire.before["uploads"] = unreachable
        await guest.flow.choose(choice)
        if change == .datesOnly {
          let event = try #require(try await guest.journal.load().first)
          let earlier = Entry.bottle(date: event.date.addingTimeInterval(-172_800), amount: nil)
          try await guest.journal.append(
            CareEvent(kind: .correction(entryID: event.id, replacement: earlier)))
        } else {
          try await addEntry()
        }
        guest.wire.before = [:]
        guest.launch()
        await guest.flow.refresh()
      }
      guest.wire.before = [:]
      let latest = try shown(guest)
      #expect(try await guest.journal.joinSummary() == latest)
      #expect(guest.member == nil)
      #expect(latest.count == original.count + (change == .datesOnly ? 0 : 1))
      if change == .datesOnly { #expect(latest.firstDay != original.firstDay) }
      #expect(guest.flow.pendingReturn?.choice == nil)
      #expect(try await guest.journal.archivedLogIDs().isEmpty)
      await guest.flow.choose(choice == .add ? .archive : .add)
      #expect(guest.member != nil)
    }

    @Test(arguments: [true, false], [true, false])
    func rejoinAsksOnlyAboutNewEntries(leaves: Bool, logs: Bool) async throws {
      let (owner, guest) = try await asked()
      await guest.flow.choose(.archive)
      let first = try #require(guest.member)
      if leaves {
        await guest.flow.confirm(.leave, enrollment: first.enrollment)
      } else {
        server.remove(first.user, from: first.log)
        await guest.flow.checkMembership()
      }
      #expect(guest.flow.sharingEnded)
      if logs { try await guest.log(.diaper(.wet)) }
      await owner.flow.refresh()
      await guest.scan(try await owner.inviteCode())
      if logs {
        #expect(try shown(guest).count == 1 && guest.member == nil)
        await guest.flow.choose(.add)
      }
      let second = try #require(guest.member)
      #expect(second.join != first.join && second.log == first.log)
      #expect(try await guest.journal.archivedLogIDs() == [first.join])
    }

    @Test(arguments: [true, false])
    func replacedEnrollmentEndsHereUntilAFreshScan(relaunch: Bool) async throws {
      let (owner, guest) = try await asked()
      await guest.flow.choose(.archive)
      let first = try #require(guest.member)
      try await guest.log(.diaper(.wet))
      let before = try await guest.entries()
      server.remove(first.user, from: first.log)
      let other = EncryptedAppPhone(server, account: guest.phone.account)
      try await other.join(owner)
      #expect(other.member?.join != first.join && other.member != nil)

      if relaunch {
        guest.launch()
        await guest.flow.refresh()
      } else {
        await guest.flow.checkMembership()
      }
      #expect(guest.flow.sharingEnded && guest.flow.record == nil && guest.member == nil)
      #expect(server.state.logs[first.log]?.members.count == 2)
      #expect(try await guest.entries() == before)
      try await guest.log(.bottle(amount: nil))
      await owner.flow.refresh()
      await guest.scan(try await owner.inviteCode())
      #expect(try shown(guest).count == 2)
      await guest.flow.choose(.add)
      #expect(guest.member?.join == other.member?.join)
    }

    /// The server doesn't know this iPhone, but the account is still in the log as before.
    @Test func missingNonceWithoutProofOfReplacementKeepsRetry() async throws {
      let (_, guest) = try await pair()
      let member = guest.member
      server.change { $0.phones = [] }
      guest.launch()
      await guest.flow.refresh()
      #expect(guest.flow.sharingStatus(live: guest.live).retry == .membership)
      #expect(!guest.flow.sharingEnded)
      let saved = try guest.flow.scope().file.read()
      #expect(saved?.logID == member?.log && saved?.joinID == member?.join)
    }
  }
#endif
