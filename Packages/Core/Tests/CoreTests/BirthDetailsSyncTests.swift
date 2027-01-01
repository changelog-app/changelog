#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// Birth date and sex in a shared log: what goes out, who wins, and what stays when sharing ends.
  struct BirthDetailsSyncTests {
    private let noon = Date(timeIntervalSince1970: 1_767_614_400)
    private let birth = BirthDate(text: "2025-11-06")!
    private let later = BirthDate(text: "2025-11-09")!
    private let store = RealStore()
    private let logID = UUID()

    private func phone(
      _ url: URL, clock: Date? = nil, before: (Journal) async throws -> Void = { _ in }
    ) async throws -> SharedPhone {
      try await SharedPhone(
        at: url, store: store, logID: logID, clock: clock ?? noon, before: before)
    }

    private func values(_ phone: SharedPhone) async throws -> BirthDetailValues {
      try await phone.journal.birthDetails().details.values
    }

    private var detailsOnServer: BirthDetailValues {
      get async { await store.details.details.values }
    }

    // MARK: Two phones

    @Test func differentFieldsAreBothKept() async throws {
      try await withJournalFile { first in
        try await withJournalFile { second in
          let (mine, theirs) = (try await phone(first), try await phone(second))
          try await mine.journal.changeBirthDetails(.birthDate(birth))
          try await theirs.journal.changeBirthDetails(.sex(.male))
          for phone in [mine, theirs, mine] { try await phone.live.synchronize() }
          let both = BirthDetailValues(birthDate: birth, sex: .male)
          #expect(try await values(mine) == both)
          #expect(try await values(theirs) == both)
        }
      }
    }

    @Test(arguments: [true, false])
    func laterChangeOfOneFieldWins(laterSendsFirst: Bool) async throws {
      try await withJournalFile { first in
        try await withJournalFile { second in
          let mine = try await phone(first)
          let theirs = try await phone(second, clock: noon + 60)
          try await mine.journal.changeBirthDetails(.birthDate(birth))
          try await theirs.journal.changeBirthDetails(.birthDate(later))
          let order = laterSendsFirst ? [theirs, mine] : [mine, theirs]
          for phone in order + order { try await phone.live.synchronize() }
          #expect(try await values(mine).birthDate == later)
          #expect(try await values(theirs).birthDate == later)
        }
      }
    }

    @Test(arguments: [0, 5 * 3600.0])
    func unseenRemovalWinsOverAnEdit(clockAhead: TimeInterval) async throws {
      try await withJournalFile { first in
        try await withJournalFile { second in
          let mine = try await phone(first)
          let theirs = try await phone(second, clock: noon + clockAhead)
          try await mine.journal.changeBirthDetails(.birthDate(birth))
          for phone in [mine, theirs] { try await phone.live.synchronize() }
          try await mine.journal.changeBirthDetails(.birthDate(nil))
          try await mine.live.synchronize()
          try await theirs.journal.changeBirthDetails(.birthDate(later))
          for phone in [theirs, mine] { try await phone.live.synchronize() }
          #expect(try await values(theirs).birthDate == nil)
          #expect(try await values(mine).birthDate == nil)

          // Whoever saw the removal can set it again.
          try await mine.journal.changeBirthDetails(.birthDate(later))
          for phone in [mine, theirs] { try await phone.live.synchronize() }
          #expect(try await values(theirs).birthDate == later)
        }
      }
    }

    // MARK: What goes out

    @Test func detailsFromBeforeSharingStayHere() async throws {
      try await withJournalFile { url in
        let phone = try await phone(url) { try await $0.changeBirthDetails(.sex(.female)) }
        try await phone.live.synchronize()
        #expect(await store.detailRequests.isEmpty)
        #expect(try await values(phone).isEmpty)
        #expect(try await phone.journal.birthDetails().shared)
        #expect(try await phone.journal.ownBirthDetails().values.sex == .female)
        try await phone.journal.stopSharing()
        #expect(try await values(phone).sex == .female)
      }
    }

    private func include(
      in url: URL, seeing row: BirthDetailsRow = BirthDetailsRow()
    ) async throws -> (journal: Journal, live: SyncSession) {
      let journal = Journal(url: url, now: { [noon] in noon })
      let join = UUID()
      let scope = SyncScope(accountID: UUID(), logID: logID)
      try await journal.changeBirthDetails(.birthDate(birth))
      let agreed = BirthDetailValues(birthDate: birth)
      #expect(
        try await !journal.includeBirthDetails(
          BirthDetailValues(birthDate: later), seeing: row, joinID: join, scope: scope),
        "Changed after the question")
      #expect(
        try await journal.includeBirthDetails(agreed, seeing: row, joinID: join, scope: scope))
      let live = try SyncSession.live(
        journal: journal, transport: store, scope: scope, caregiverID: join)
      await #expect(throws: SyncSessionError.realDataBlocked) { try await live.synchronize() }
      #expect(await store.detailRequests.isEmpty, "Sent before joining finished")
      try await journal.finishJoin(
        logID: logID, joinID: join, choice: .add, summary: journal.joinSummary(),
        arrived: .init(lines: []),
        scope: scope)
      return (journal, live)
    }

    @Test func agreedValuesGoOutOnce() async throws {
      try await withJournalFile { url in
        let (_, live) = try await include(in: url)
        for _ in 0..<2 { try await live.synchronize() }
        #expect(await store.detailRequests.count == 1)
        #expect(await detailsOnServer == BirthDetailValues(birthDate: birth))
      }
    }

    @Test func logThatGotDetailsMeanwhileKeepsThem() async throws {
      try await withJournalFile { url in
        let (journal, live) = try await include(in: url)
        let theirs = BirthDetailValues(birthDate: later, sex: .male)
        try await store.setDetails(birthDate: later, sex: .male)
        for _ in 0..<2 { try await live.synchronize() }
        #expect(await detailsOnServer == theirs)
        #expect(await store.sent.isEmpty, "Sent after the yes had expired")
        #expect(try await journal.birthDetails().details.values == theirs)
      }
    }

    @Test func skippingDropsAnEarlierAnswer() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let (join, scope) = (UUID(), SyncScope(accountID: UUID(), logID: logID))
        try await journal.changeBirthDetails(.birthDate(birth))
        #expect(
          try await journal.includeBirthDetails(
            BirthDetailValues(birthDate: birth), seeing: BirthDetailsRow(), joinID: join,
            scope: scope))
        try await journal.skipBirthDetails(joinID: join, scope: scope)
        try await journal.finishJoin(
          logID: logID, joinID: join, choice: .add, summary: journal.joinSummary(),
          arrived: .init(lines: []),
          scope: scope)
        try await SyncSession.live(
          journal: journal, transport: store, scope: scope, caregiverID: join
        ).synchronize()
        #expect(await store.detailRequests.isEmpty)
        #expect(try await journal.ownBirthDetails().values.birthDate == birth)
      }
    }

    // MARK: Failures and the end

    @Test func detailsGoOutWithTheEntries() async throws {
      try await withJournalFile { url in
        let phone = try await phone(url)
        let diaper = try await phone.log(1, .diaper(.wet))
        try await phone.journal.changeBirthDetails(.sex(.male))
        await store.disconnect(true)
        try await phone.live.synchronize()
        #expect(try await values(phone).sex == .male)

        await store.disconnect(false)
        try await phone.restarted(store).live.synchronize()
        #expect(await store.uploads == [diaper])
        #expect(await store.sent.count == 1)
        #expect(await detailsOnServer.sex == .male)
      }
    }

    @Test func changeDuringARequestIsSentNext() async throws {
      try await withJournalFile { url in
        let phone = try await phone(url)
        try await phone.journal.changeBirthDetails(.birthDate(birth))
        await store.afterUpload { [journal = phone.journal, later] in
          try await journal.changeBirthDetails(.birthDate(later))
        }
        for _ in 0..<2 { try await phone.live.synchronize() }
        #expect(await detailsOnServer.birthDate == later)
        #expect(try await values(phone).birthDate == later)
      }
    }

    @Test func sharedDetailsStayAfterSharingAndNeverReachTheNextLog() async throws {
      try await withJournalFile { url in
        let theirs = BirthDetailValues(birthDate: later, sex: .male)
        try await store.setDetails(birthDate: later, sex: .male)
        let phone = try await phone(url) {
          try await $0.changeBirthDetails(.birthDate(birth))
          try await $0.changeBirthDetails(.sex(.female))
        }
        try await phone.live.synchronize()
        #expect(try await values(phone) == theirs)
        try await phone.journal.stopSharing()
        #expect(try await values(phone) == theirs, "They replace the own ones as a set")

        let (journal, other) = (phone.journal, RealStore())
        let (join, scope) = (UUID(), SyncScope(accountID: UUID(), logID: UUID()))
        try await journal.finishJoin(
          logID: scope.logID, joinID: join, choice: .add,
          summary: journal.joinSummary(), arrived: .init(lines: []), scope: scope)
        try await SyncSession.live(
          journal: journal, transport: other, scope: scope, caregiverID: join
        ).synchronize()
        #expect(await other.detailRequests.isEmpty)
        #expect(try await journal.birthDetails().details.isUntouched)
      }
    }
  }

  /// Set, removed and set again before the log answered.
  struct BirthDetailsRepeatedChangeTests {
    private let store = RealStore()

    /// A phone whose log holds a removal of both fields that it has seen.
    private func afterRemoval(
      _ body: (SharedPhone) async throws -> Void
    ) async throws {
      try await withJournalFile { url in
        let phone = try await SharedPhone(
          at: url, store: store, logID: UUID(), clock: Date(timeIntervalSince1970: 1_767_614_400)
        )
        for change in [set, removed] {
          for one in change { try await phone.journal.changeBirthDetails(one) }
          try await phone.live.synchronize()
        }
        #expect(await store.details.details.birthDate?.value == nil)
        #expect(await store.details.details.birthDate != nil)
        try await body(phone)
      }
    }

    private let set: [BirthDetailChange] = [
      .birthDate(BirthDate(text: "2025-11-06")!), .sex(.female),
    ]
    private let removed: [BirthDetailChange] = [.birthDate(nil), .sex(nil)]
    private let again: [BirthDetailChange] = [
      .birthDate(BirthDate(text: "2025-11-09")!), .sex(.male),
    ]
    private let expected = BirthDetailValues(birthDate: BirthDate(text: "2025-11-09")!, sex: .male)

    private func expectSetAgain(_ phone: SharedPhone) async throws {
      #expect(await store.details.details.values == expected)
      #expect(try await phone.journal.birthDetails().details.values == expected)
    }

    @Test func unsentRemovalDoesNotHideTheSeenOne() async throws {
      try await afterRemoval { phone in
        await store.disconnect(true)
        for change in set + removed + again {
          try await phone.journal.changeBirthDetails(change)
          try await phone.live.synchronize()
        }
        await store.disconnect(false)
        try await phone.restarted(store).live.synchronize()
        try await expectSetAgain(phone)
      }
    }

    @Test func removalWithALostReplyCountsAsSeen() async throws {
      try await afterRemoval { phone in
        for change in set { try await phone.journal.changeBirthDetails(change) }
        try await phone.live.synchronize()
        for change in removed { try await phone.journal.changeBirthDetails(change) }
        await store.afterUpload { throw SyncFailure.offline }
        try await phone.live.synchronize()
        #expect(await store.details.details.values.isEmpty)
        for change in again { try await phone.journal.changeBirthDetails(change) }
        try await phone.live.synchronize()
        try await expectSetAgain(phone)
      }
    }

    /// A change nobody can take still replaced the one before it, which arrives only afterwards.
    @Test func lateChangeReplacedByAnIgnoredOneHasNoEffect() async throws {
      try await withJournalFile { other in
        try await afterRemoval { phone in
          for change in again { try await phone.journal.changeBirthDetails(change) }
          let partner = try await SharedPhone(
            at: other, store: store, logID: phone.scope.logID,
            clock: Date(timeIntervalSince1970: 1_767_614_400))
          for one in [phone, partner] { try await one.live.synchronize() }
          let row = await store.details.details
          let stamp = CareEvent.HLC(wall: 1_767_700_000_000, counter: 0)
          let late = BirthDetail(value: BirthDate(text: "2025-11-07"), stamp: stamp)
          let seen = try #require(row.birthDate?.id)
          try await store.add(
            WaitingBirthDetails(
              birthDate: WaitingDetail(
                change: BirthDetail(value: BirthDate(text: "2099-01-01"), stamp: stamp),
                seen: [seen, late.id])))
          // One phone reads in between, the other reads both at once.
          try await phone.live.synchronize()
          try await store.add(
            WaitingBirthDetails(birthDate: WaitingDetail(change: late, seen: [seen])))
          for one in [phone, partner] {
            try await one.live.synchronize()
            try await expectSetAgain(one)
          }
        }
      }
    }

    @Test func someoneElsesUnseenRemovalStillWins() async throws {
      try await afterRemoval { phone in
        for change in set + removed + again { try await phone.journal.changeBirthDetails(change) }
        try await store.setDetails(birthDate: nil, sex: nil)
        try await phone.live.synchronize()
        #expect(await store.details.details.values.isEmpty)
        #expect(try await phone.journal.birthDetails().details.values.isEmpty)
      }
    }
  }
#endif
