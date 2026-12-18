import Core
import Foundation
import Testing

// Run in the pre-grams Core package; see docs/backup-format.md.
@Test func preGramsReaderKeepsUnknownRowAndRefusesPartialBackup() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let url = directory.appendingPathComponent("events.jsonl")
  let journal = Journal(url: url)
  let first = CareEvent(kind: .diaper(.wet))
  try await journal.append(first)
  let grams = """
    {"v":2,"id":"00000000-0000-4000-8000-000000000001","at":1,"by":null,"hlc":[1,0],\
    "type":"growth","measurement":{"weight":{"unit":"grams","value":4200}}}
    """
  let mixed = try Data(contentsOf: url) + Data((grams + "\n").utf8)
  try mixed.write(to: url)

  let olderReader = Journal(url: url)
  #expect(try await olderReader.load() == [first])
  #expect(try await olderReader.skippedLineCount() == 1)
  await #expect(throws: JournalError.unsupportedHistory) { try await olderReader.eventsForBackup() }
  await #expect(throws: JournalError.unsupportedHistory) { try await olderReader.restore([first]) }
  #expect(try Data(contentsOf: url) == mixed)

  let next = CareEvent(kind: .diaper(.mixed))
  try await olderReader.append(next)
  let reopened = Journal(url: url)
  #expect(try await reopened.load() == [first, next])
  #expect(try await reopened.skippedLineCount() == 1)
  #expect(try Data(contentsOf: url).starts(with: mixed))
}
