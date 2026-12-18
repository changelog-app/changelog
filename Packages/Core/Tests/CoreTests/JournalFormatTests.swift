import Foundation
import Testing

@testable import Core

struct JournalFormatTests {
  private let id = "ace00000-0000-4000-8000-000000000001"

  private func line(_ fields: String, version: Int = 2) -> String {
    #"{"id":"\#(id)", "v":\#(version),"by":null,"hlc":[10,0],\#(fields)}"#
  }

  @Test func mixedGrowthBackupPreservesStoredUnitsAndJournalBytes() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      try await journal.prepareFile()
      let fields =
        #""at":11,"type":"growth","measurement":{"weight":{"unit":"pounds","value":9.25}}"#
      let bytes = Data((line(fields) + "\n").utf8)
      try bytes.write(to: url)
      let events = try await journal.eventsForBackup()
      guard case .growth(let growth) = try #require(events.first).kind else {
        Issue.record("Expected growth event")
        return
      }
      #expect(growth.weight?.unit == .pounds && growth.weight?.value == 9.25)
      #expect(try await journal.load().elementsEqual(events, by: CareEvent.sameRecord))
      #expect(try Data(contentsOf: url) == bytes)
      let siblings = try FileManager.default.contentsOfDirectory(
        atPath: url.deletingLastPathComponent().path)
      #expect(siblings == [url.lastPathComponent])
    }
  }

  @Test func appendPreservesMixedHistoryVerbatimAndCountsSkipsPerReplay() async throws {
    try await withJournalFile { url in
      let legacy =
        #"{"id":"ace00000-0000-4000-8000-000000000002","date":5,"kind":{"pumpStart":{}}}"#
      let history =
        [
          legacy, line(#""at":10, "type":"diaper", "diaper":"wet""#),
          line(#""at":11,"type":"future""#), line(#""at":12,"type":"diaper","diaper":"future""#),
          #"{"v":3,"id":"ace00000-0000-4000-8000-000000000003"}"#,
        ].joined(separator: "\n") + "\n"
      // Clock at the event time: the stamp is [at, 0]; the legacy line is quarantined.
      let journal = Journal(url: url, now: { Date(timeIntervalSince1970: 1) })
      _ = try await journal.load()
      try Data((history + "partial").utf8).write(to: url)
      let localID = try #require(UUID(uuidString: "ace00000-0000-4000-8000-000000000004"))
      let local = CareEvent(id: localID, date: Date(timeIntervalSince1970: 1), kind: .diaper(.wet))
      #expect(try await journal.skippedLineCount() == 3)
      try await journal.append(local)
      let expectedLine = """
        {"at":1000,"by":null,"diaper":"wet","hlc":[1000,0],"id":"\(localID.uuidString.lowercased())",\
        "type":"diaper","v":2}
        """
      #expect(try Data(contentsOf: url) == Data((history + expectedLine + "\n").utf8))
      let reopened = Journal(url: url)
      #expect(try await reopened.load().map(\.kind) == [.pumpStart, .diaper(.wet), .diaper(.wet)])
      #expect(try await reopened.skippedLineCount() == 3)
    }
  }

  @Test func malformedCompleteLinesBlockAppendWithoutChangingBytes() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      _ = try await journal.load()
      let good = line(#""at":1,"type":"pumpStart""#)
      for malformed in [
        "{}", "bad", line(#""at":"1","type":"future""#),
        line(#""at":1,"type":"future","unused":"\q""#),
        line(#""at":1,"type":"pumpStart","unused":01"#),
        line(#""at":1,"type":"future","#), line(#""at":1,"type":"future","unused":[true,]"#),
        line(#""at":1,"type":"diaper","diaper":17"#), #"{"v":3,"id":"not-a-uuid"}"#,
        line(#""at":1,"type":"pumpAmount","amountValue":1,"amountUnit":"future""#),
        line(#""at":1,"type":"pump","durationSec":"no","amountValue":1,"amountUnit":"future""#),
        line(#""at":1,"type":"bottle","milk":17,"amountValue":1,"amountUnit":"future""#),
        line(#""at":1,"type":"correction","entry":"\#(id)","replacement":{"kind":"future"}"#),
        line(
          #""at":1,"type":"growth","measurement":{"weight":{"unit":"future","value":2},"length":3}"#
        ),
      ] {
        let bytes = Data("\(good)\n\(malformed)\n\(good)\n".utf8)
        try bytes.write(to: url)
        await #expect(throws: JournalError.corrupted) { try await journal.load() }
        await #expect(throws: JournalError.corrupted) {
          try await journal.append(CareEvent(kind: .diaper(.wet)))
        }

        #expect(try Data(contentsOf: url) == bytes)
      }
    }
  }

  @Test func unknownWeightUnitSurvivesAppendAndReplayVerbatim() async throws {
    try await withJournalFile { url in
      let unknown = line(
        #""at":11,"type":"growth","measurement":{"weight":{"unit":"futureWeight","value":4.2}}"#
      )
      let original = Data((unknown + "\n").utf8)
      _ = try await Journal(url: url).load()
      try original.write(to: url)
      let journal = Journal(url: url)
      let entry = CareEvent(kind: .diaper(.wet))
      #expect(try await journal.load().isEmpty)
      try await journal.append(entry)
      let reopened = Journal(url: url)
      #expect(try await reopened.load() == [entry])
      #expect(try await reopened.skippedLineCount() == 1)
      #expect(try Data(contentsOf: url).starts(with: original))
    }
  }

  @Test func restoresLegacyNoteWithSubmillisecondDate() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      _ = try await journal.load()
      let legacy = #"{"id":"\#(id)","date":5.00025,"kind":{"note":{"_0":"Sample"}}}"#
      try Data((legacy + "\n").utf8).write(to: url)
      let note = try #require(try await Timeline(events: journal.load()).entries.first)
      try await journal.append(CareEvent(kind: .correction(entryID: note.id, replacement: nil)))
      try await journal.append(
        CareEvent(kind: .correction(entryID: note.id, replacement: note.value)))
      let restored = try #require(try await Timeline(events: journal.load()).entries.first)
      #expect(
        restored.value == .note(date: Date(timeIntervalSinceReferenceDate: 5), text: "Sample"))
    }
  }

  @Test func lineLimitCountsBytesWithoutTheNewline() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      _ = try await journal.load()
      let event = line(#""at":10,"type":"future""#)
      let padded = event + String(repeating: " ", count: 4096 - event.utf8.count)
      try Data((padded + "\n").utf8).write(to: url)
      #expect(try await journal.skippedLineCount() == 1)
      try Data((padded + " \n").utf8).write(to: url)
      await #expect(throws: JournalError.corrupted) { try await journal.load() }

      let torn = Data((padded + " ").utf8)
      try torn.write(to: url)
      #expect(try await journal.load().isEmpty)
      let oversized = CareEvent(kind: .note(String(repeating: "👩‍🚀", count: NoteText.maxLength)))
      await #expect(throws: JournalError.lineTooLong) { try await journal.append(oversized) }
      #expect(try Data(contentsOf: url) == torn)
    }
  }
}
