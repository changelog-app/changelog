import Foundation
import Testing

@testable import Core

struct ScopedSharingHistoryTests {
  @Test func readsExistingHistoryWithoutPreparingOrMixingScopes() async throws {
    try await withJournalFile { url in
      let scope = SyncScope(accountID: UUID(), logID: UUID())
      let enrollment = UUID()
      let journal = Journal(practiceURL: url, readBack: nil)
      #expect(try await journal.sharingHistory(scope, enrollment: enrollment) == nil)
      #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))

      let event = CareEvent(kind: .diaper(.wet), by: enrollment)
      try await journal.append(event)
      let before = try Data(contentsOf: url)
      let never = try #require(await journal.sharingHistory(scope, enrollment: enrollment))
      #expect(never.lastSync == nil && never.pendingCount == 1)
      #expect(try Data(contentsOf: url) == before)

      try await journal.recordSync(scope)
      let relaunched = Journal(practiceURL: url, readBack: nil)
      let history = try #require(await relaunched.sharingHistory(scope, enrollment: enrollment))
      #expect(history.lastSync != nil && history.pendingCount == 1)
      let otherScope = SyncScope(accountID: UUID(), logID: scope.logID)
      let other = try #require(await relaunched.sharingHistory(otherScope, enrollment: UUID()))
      #expect(other.lastSync == nil && other.pendingCount == 0)
    }
  }
}
