import Foundation
import Testing

@testable import Core

struct GrowthMigrationTests {
  private let rootID = "aaaaaaaa-0000-4000-8000-000000000001"
  private let editID = "bbbbbbbb-0000-4000-8000-000000000002"
  private let author = "cccccccc-0000-4000-8000-000000000003"

  private func copies(_ url: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(
      at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil
    ).filter { $0.lastPathComponent.hasPrefix(Journal.growthCopyPrefix) }
  }

  private var root: String {
    """
    {"id":"\(rootID)","date":5.00025,"kind":{"growth":{"_0":\
    {"weight":{"value":4.200123456789,"unit":"kilograms"}}}}}
    """
  }

  @Test func migrateGrowthAndCorrectionWithoutChangingHistory() async throws {
    try await withJournalFile { url in
      let edit = """
        {"v":2,"id":"\(editID)","at":978307226000,"by":"\(author)","hlc":[978307227000,2],\
        "type":"correction","entry":"\(rootID)","observed":["\(rootID)"],"extra":"retain",\
        "replacement":{"kind":"growth","at":978307225000,"measurement":\
        {"weight":{"value":21,"unit":"pounds","extra":7},"headCircumference":{"value":9.5,"unit":"inches"}}}}
        """
      let opaque = #"{"v":4, "id":"dddddddd-0000-4000-8000-000000000004"}"#
      let original = Data("\(root)\n\(opaque)\n\(edit)\ntorn".utf8)
      let start = Date(timeIntervalSince1970: 1_000_000_000)
      let journal = Journal(url: url, now: { start })
      try await journal.prepareFile()
      try original.write(to: url)
      let before = try Journal.replay(original).events
      #expect(try await journal.load().elementsEqual(before, by: CareEvent.sameRecord))
      #expect(try Data(contentsOf: url) == original)
      #expect(try await !journal.hasUpgradedGrowthStorage)
      try await journal.upgradeGrowthStorage()
      let events = try await journal.load()
      #expect(events.elementsEqual(before.map(\.canonicalizingGrowth), by: CareEvent.sameRecord))
      #expect(events.first?.date == Date(timeIntervalSinceReferenceDate: 5.00025))
      let updated = try Data(contentsOf: url)
      let lines = try #require(String(data: updated, encoding: .utf8)).components(separatedBy: "\n")
      #expect(lines.count == 4)
      #expect(lines[1] == opaque)
      #expect(lines[3] == "torn")
      #expect(lines[0].contains(#""unit":"grams""#))
      #expect(lines[2].contains(#""unit":"centimeters""#))
      #expect(lines[2].contains(#""unit":"grams""#))
      #expect(lines[2].contains(#""extra":"retain""#))
      #expect(lines[2].contains(#""extra":7"#))
      let oneWeek = start.addingTimeInterval(7 * 86_400)
      _ = try await Journal(url: url, now: { oneWeek.addingTimeInterval(-1) }).load()
      let backups = try copies(url)
      #expect(backups.count == 1)
      let retained = try #require(backups.first)
      try Journal.verifyProtection(at: retained)
      #expect(try Data(contentsOf: retained) == original)
      _ = try await Journal(url: url, now: { oneWeek }).load()
      #expect(try copies(url).isEmpty)
      #expect(try Data(contentsOf: url) == updated)
    }
  }

  @Test func invalidOrOverflowLegacyGrowthIsNotClampedOrRemoved() async throws {
    try await withJournalFile { url in
      let raw = Data(
        (root.replacingOccurrences(of: "4.200123456789", with: "1e306") + "\n"
          + root.replacingOccurrences(of: "4.200123456789", with: "-4.2") + "\n").utf8)
      let journal = Journal(url: url)
      try await journal.prepareFile()
      try raw.write(to: url)
      try await journal.upgradeGrowthStorage()
      let events = try await journal.load()
      #expect(events.count == 2)
      #expect(try Data(contentsOf: url) == raw)
      #expect(try copies(url).isEmpty)
      let original = GrowthMeasurement(weight: .init(value: 1e306, unit: .kilograms))
      let edit = GrowthMeasurement(weight: original.weight, length: .init(value: 15, unit: .inches))
      #expect(!edit.isValid)
      #expect(edit.isValid(preserving: original))
      #expect(!edit.isValid(preserving: .init(weight: .init(value: 1.1e306, unit: .kilograms))))
    }
  }

  @Test func ambiguousGrowthMetadataSurvivesOpenAppendAndReplay() async throws {
    try await withJournalFile { url in
      let ambiguous = root.replacingOccurrences(
        of: #""date":5.00025"#, with: #""date":5.00025,"date":6.00025"#)
      let bytes = Data((ambiguous + "\n").utf8)
      let first = try #require(try Journal.replay(bytes).events.first)
      let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
      let serializedDate = try #require(object["date"] as? Double)
      let journal = Journal(url: url)
      try await journal.prepareFile()
      try bytes.write(to: url)
      #expect(try await journal.load() == [first])
      try await journal.upgradeGrowthStorage()
      let next = CareEvent(kind: .diaper(.wet))
      try await journal.append(next)
      let verbatim = try Data(contentsOf: url).starts(with: bytes)
      #expect(
        try await Journal(url: url).load() == [verbatim ? first : first.canonicalizingGrowth, next])
      if first.date != Date(timeIntervalSinceReferenceDate: serializedDate) {
        #expect(verbatim)
        #expect(try copies(url).isEmpty)
      } else if !verbatim {
        let retained = try #require(try copies(url).first)
        #expect(try Data(contentsOf: retained) == bytes)
      }
    }
  }

  @Test func failedMigrationSwapLeavesOnlyOriginalHistory() async throws {
    try await withJournalFile { url in
      try await Journal(url: url).prepareFile()
      let bytes = Data((root + "\n").utf8)
      try bytes.write(to: url)
      let staged = StagedWrite { stage in
        if stage == .swap, try !copies(url).isEmpty { throw JournalError.verificationFailed }
      }
      let journal = Journal(url: url, now: Date.init, staged: staged)
      await #expect(throws: JournalError.verificationFailed) {
        try await journal.upgradeGrowthStorage()
      }
      #expect(try Data(contentsOf: url) == bytes)
      #expect(try copies(url).isEmpty)
      try await Journal(url: url).upgradeGrowthStorage()
      #expect(try Data(contentsOf: url) != bytes)
    }
  }

  @Test func explicitUpgradeNeverConvertsSubsequentRestoresOrMerges() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      try await journal.upgradeGrowthStorage()
      let restored = try JSONDecoder().decode(CareEvent.self, from: Data(root.utf8))
      #expect(try await journal.restore([restored]) == 1)
      let remote = """
        {"v":2,"id":"\(editID)","at":978307226000,"by":"\(author)","hlc":[978307227000,2],\
        "type":"growth","measurement":{"length":{"unit":"inches","value":10.25}}}
        """
      #expect(try await journal.merge([remote]).appended == 1)
      let bytes = try Data(contentsOf: url)
      let expected = [restored, try JSONDecoder().decode(CareEvent.self, from: Data(remote.utf8))]
      for opened in [journal, Journal(url: url)] {
        #expect(try await opened.hasUpgradedGrowthStorage)
        try await opened.upgradeGrowthStorage()
        #expect(
          try await opened.eventsForBackup().elementsEqual(expected, by: CareEvent.sameRecord))
        #expect(try Data(contentsOf: url) == bytes)
        #expect(try copies(url).isEmpty)
      }
      try FileManager.default.removeItem(at: url.deletingLastPathComponent())
      #expect(try await !journal.hasUpgradedGrowthStorage)
    }
  }
}
