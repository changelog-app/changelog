import Foundation
import Testing

@testable import Core

/// Birth date and sex on one phone.
struct BirthDetailsTests {
  private let birth = BirthDate(text: "2026-08-06")!

  @Test func savesAndRemovesEachAlone() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      #expect(try await journal.birthDetails().details.isUntouched)
      try await journal.changeBirthDetails(.birthDate(birth))
      try await journal.changeBirthDetails(.sex(.male))
      let again = Journal(url: url)
      let (details, shared) = try await again.birthDetails()
      #expect(details.values == BirthDetailValues(birthDate: birth, sex: .male))
      #expect(!shared)
      try await again.changeBirthDetails(.birthDate(nil))
      #expect(try await again.birthDetails().details.values == BirthDetailValues(sex: .male))
    }
  }

  @Test(arguments: StagedWrite.Stage.allCases)
  func interruptedWriteKeepsTheOldValues(stage: StagedWrite.Stage) async throws {
    try await withJournalFile { url in
      try await Journal(url: url).changeBirthDetails(.sex(.female))
      let failing = Journal(
        url: url, now: Date.init,
        staged: StagedWrite { if $0 == stage { throw StagedWriteFailure() } })
      await #expect(throws: StagedWriteFailure.self) {
        try await failing.changeBirthDetails(.birthDate(birth))
      }
      let values = try await Journal(url: url).birthDetails().details.values
      #expect(values == BirthDetailValues(sex: .female))
    }
  }
}
