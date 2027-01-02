#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// Joining with Create or Add sends what is set here, unless the log has either detail.
  struct BirthDetailsJoinTests {
    private let birth = BirthDate(text: "2025-11-06")!
    private let later = BirthDate(text: "2025-11-09")!
    private let store = RealStore()
    private let join = UUID()
    private let scope = SyncScope(accountID: UUID(), logID: UUID())

    private func finish(
      _ journal: Journal, _ choice: JoinChoice = .add, sends: Bool = true
    ) async throws {
      try await journal.finishJoin(
        logID: scope.logID, joinID: join, choice: choice, summary: journal.joinSummary(),
        arrived: store.arrived, sendsDetails: sends, scope: scope)
    }

    private func session(_ journal: Journal) throws -> SyncSession {
      try .live(journal: journal, transport: store, scope: scope, caregiverID: join)
    }

    private func set(_ values: BirthDetailValues, in journal: Journal) async throws {
      try await journal.changeBirthDetails(.birthDate(values.birthDate))
      try await journal.changeBirthDetails(.sex(values.sex))
    }

    /// The log's own, from nothing to both.
    static let logs: [BirthDetailValues] = [
      .init(), .init(birthDate: BirthDate(text: "2025-11-12")), .init(sex: .male),
      .init(birthDate: BirthDate(text: "2025-11-12"), sex: .male),
    ]

    @Test(arguments: logs, [JoinChoice.add, .archive])
    func logWithEitherKeepsItsOwn(_ theirs: BirthDetailValues, choice: JoinChoice) async throws {
      try await withJournalFile { url in
        let (journal, own) = (Journal(url: url), BirthDetailValues(birthDate: birth, sex: .female))
        try await set(own, in: journal)
        if !theirs.isEmpty {
          try await store.setDetails(birthDate: theirs.birthDate, sex: theirs.sex)
        }
        try await finish(journal, choice)
        for _ in 0..<2 { try await session(journal).synchronize() }
        let sends = theirs.isEmpty && choice == .add
        #expect(await store.detailRequests.count == (sends ? 1 : 0))
        #expect(await store.details.details.values == (sends ? own : theirs))
        #expect(try await journal.birthDetails().details.values == (sends ? own : theirs))
        #expect(try await journal.ownBirthDetails().values == own)
      }
    }

    @Test func unreadableUploadLetsOnlyTheEntriesGo() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let entry = CareEvent(kind: .diaper(.wet))
        try await journal.append(entry)
        try await journal.changeBirthDetails(.birthDate(birth))
        await store.add(nil)
        try await finish(journal)
        try await session(journal).synchronize()
        #expect(await store.uploads == [entry.id])
        #expect(await store.detailRequests.isEmpty)
        #expect(try await journal.ownBirthDetails().values.birthDate == birth)
      }
    }

    enum Retry: CaseIterable { case newer, removed, signedOut, nobodyTapped }

    /// The app ended after the decision and before joining had finished. An "include" of the version
    /// that still asked left the same behind.
    @Test(arguments: Retry.allCases)
    func retryDecidesAnew(_ retry: Retry) async throws {
      try await withJournalFile { url in
        let first = Journal(url: url)
        try await first.changeBirthDetails(.birthDate(birth))
        try await first.joinBirthDetails(sendsOwn: true, joinID: join, scope: scope)
        let journal = Journal(url: url)
        var expected = BirthDetailValues(birthDate: birth)
        switch retry {
        case .newer:
          expected = BirthDetailValues(birthDate: later, sex: .female)
          try await set(expected, in: journal)
        case .removed:
          expected = BirthDetailValues()
          try await journal.changeBirthDetails(.birthDate(nil))
        case .signedOut: try await journal.stopSharing()
        case .nobodyTapped: expected = BirthDetailValues()
        }
        #expect(try await !journal.birthDetails().shared)
        try await finish(journal, sends: retry != .nobodyTapped)
        try await session(journal).synchronize()
        #expect(await store.detailRequests.count == (expected.isEmpty ? 0 : 1))
        #expect(await store.details.details.values == expected)
      }
    }

    /// Back in the log without an answer: what changed here meanwhile stays here, and the log's
    /// details show at once.
    @Test func resumingSendsNothing() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let theirs = BirthDetailValues(sex: .male)
        try await finish(journal)
        try await journal.stopSharing()
        try await journal.changeBirthDetails(.birthDate(birth))
        try await store.setDetails(birthDate: nil, sex: .male)
        let arrived = await store.arrived
        #expect(
          try await journal.returnToLog(joinID: join, scope: scope, arrived: arrived) == .resumed)
        #expect(try await journal.birthDetails().details.values == theirs)
        try await session(journal).synchronize()
        #expect(await store.detailRequests.isEmpty)
        #expect(await store.details.details.values == theirs)
      }
    }

    enum Change: CaseIterable { case edited, removed }

    /// The log has the value that joining sent, the phone doesn't know yet, and the user changes it.
    @Test(arguments: Change.allCases, [true, false])
    func changeAfterALostFirstReplyStands(_ change: Change, restarts: Bool) async throws {
      try await withJournalFile { url in
        var journal = Journal(url: url)
        try await journal.changeBirthDetails(.birthDate(birth))
        try await journal.changeBirthDetails(.sex(.female))
        let both = BirthDetailValues(birthDate: birth, sex: .female)
        try await finish(journal)
        await store.afterUpload { throw SyncFailure.offline }
        var live = try session(journal)
        try await live.synchronize()
        #expect(await store.details.details.values == both)

        if restarts {
          journal = Journal(url: url)
          live = try session(journal)
        }
        let sex: BabySex? = change == .edited ? .male : nil
        try await journal.changeBirthDetails(.sex(sex))
        try await live.synchronize()
        let expected = BirthDetailValues(birthDate: birth, sex: sex)
        #expect(await store.details.details.values == expected)
        #expect(try await journal.birthDetails().details.values == expected)
      }
    }
  }
#endif
