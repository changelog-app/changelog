#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// "Include" covers the values it was given for, and changes made afterwards count like any other.
  struct BirthDetailsAnswerTests {
    @Test func changedDetailsCannotGoOutWithAnEarlierAnswer() async throws {
      let (birth, store, logID) = (BirthDate(text: "2025-11-06")!, RealStore(), UUID())
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { url in
          let journal = Journal(url: url)
          let (join, scope) = (UUID(), SyncScope(accountID: UUID(), logID: logID, practice: false))
          try await journal.changeBirthDetails(.birthDate(birth))
          #expect(
            try await journal.includeBirthDetails(
              BirthDetailValues(birthDate: birth), seeing: BirthDetailsRow(), joinID: join,
              scope: scope))
          #expect(try await journal.birthDetailsAnswerHolds(joinID: join, scope: scope))
          try await journal.changeBirthDetails(.birthDate(nil))
          await #expect(throws: BirthDetailsChanged.self) {
            try await journal.finishJoin(
              logID: logID, joinID: join, choice: .add, summary: journal.joinSummary(), lines: [],
              scope: scope)
          }
          #expect(try await journal.joinReceipt(logID: logID, joinID: join, scope: scope) == nil)

          try await journal.dropBirthDetailsAnswer(joinID: join, scope: scope)
          try await journal.finishJoin(
            logID: logID, joinID: join, choice: .add, summary: journal.joinSummary(), lines: [],
            scope: scope)
          try await SyncSession.live(
            journal: journal, transport: store, scope: scope, caregiverID: join
          ).synchronize()
          #expect(await store.detailRequests.isEmpty)
        }
      }
    }

    /// Signed out before joining had finished, so no receipt says that it began.
    @Test(arguments: [true, false])
    func signOutEndsAnOpenAnswer(signsOut: Bool) async throws {
      let (birth, store, logID) = (BirthDate(text: "2025-11-06")!, RealStore(), UUID())
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { url in
          let journal = Journal(url: url)
          let (join, scope) = (UUID(), SyncScope(accountID: UUID(), logID: logID, practice: false))
          try await journal.changeBirthDetails(.birthDate(birth))
          #expect(
            try await journal.includeBirthDetails(
              BirthDetailValues(birthDate: birth), seeing: BirthDetailsRow(), joinID: join,
              scope: scope))
          try await journal.stopSharing(except: signsOut ? nil : scope.accountID)
          try await journal.finishJoin(
            logID: logID, joinID: join, choice: .add, summary: journal.joinSummary(), lines: [],
            scope: scope)
          try await SyncSession.live(
            journal: journal, transport: store, scope: scope, caregiverID: join
          ).synchronize()
          #expect(await store.detailRequests.isEmpty == signsOut)
          #expect(try await journal.ownBirthDetails().values.birthDate == birth)
        }
      }
    }

    enum Change: CaseIterable { case edited, removed }

    /// The log has the included value, the phone doesn't know yet, and the user changes it.
    @Test(arguments: Change.allCases, [true, false])
    func changeAfterALostFirstReplyStands(_ change: Change, restarts: Bool) async throws {
      let (birth, store, logID) = (BirthDate(text: "2025-11-06")!, RealStore(), UUID())
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { url in
          var journal = Journal(url: url)
          let (join, scope) = (UUID(), SyncScope(accountID: UUID(), logID: logID, practice: false))
          try await journal.changeBirthDetails(.birthDate(birth))
          try await journal.changeBirthDetails(.sex(.female))
          let both = BirthDetailValues(birthDate: birth, sex: .female)
          #expect(
            try await journal.includeBirthDetails(
              both, seeing: BirthDetailsRow(), joinID: join, scope: scope))
          try await journal.finishJoin(
            logID: logID, joinID: join, choice: .add, summary: journal.joinSummary(), lines: [],
            scope: scope)
          await store.loseDetailsReply()
          var live = try SyncSession.live(
            journal: journal, transport: store, scope: scope, caregiverID: join)
          try await live.synchronize()
          #expect(await store.details.details.values == both)

          if restarts {
            journal = Journal(url: url)
            live = try .live(journal: journal, transport: store, scope: scope, caregiverID: join)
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
  }
#endif
