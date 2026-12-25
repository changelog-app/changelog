import Foundation
import Testing

@testable import Core

struct JournalNewerTests {
  private func line(_ fields: String, id: UUID = UUID()) -> String {
    let key = id.uuidString.lowercased()
    return #"{"v":2,"id":"\#(key)","at":1,"by":null,"hlc":[1,0],\#(fields)}"#
  }

  private func edit(_ entry: UUID, seeing observed: UUID) -> String {
    line(
      """
      "type":"correction","entry":"\(entry)","observed":["\(observed)"],"replacement":{"kind":"future"}
      """)
  }

  private func count(_ lines: [String]) throws -> NewerEntries {
    try Journal.replay(Data((lines.joined(separator: "\n") + "\n").utf8)).newerEntries
  }

  @Test func countsDistinctRootsAndGroupsSwitchesAndEdits() throws {
    let start = UUID()
    let root = line(#""type":"nursingStart","side":"future""#, id: start)
    let side = line(#""type":"nursingSwitch","start":"\#(start)","side":"future""#)
    let bottle = line(#""type":"bottle","milk":"future""#)
    let diaper = line(#""type":"diaper","diaper":"future""#)
    let growth = line(
      #""type":"growth","measurement":{"weight":{"value":1,"unit":"future"}}"#)
    #expect(try count([root, root, side, edit(start, seeing: start)]) == .count(1))
    #expect(try count([root, bottle, diaper, growth]) == .count(4))
  }

  @Test func resolvesAmountsAgainstStopOrPastPumpRegardlessOfOrder() throws {
    let start = UUID()
    let stop = UUID()
    let past = UUID()
    let volume = #""amountValue":1,"amountUnit":"future""#
    let amount = line(#""type":"pumpAmount","stop":"\#(stop)",\#(volume)"#)
    let ended = line(#""type":"pumpStop","start":"\#(start)""#, id: stop)
    let conflict = line(#""type":"pumpStop","start":"\#(UUID())""#, id: stop)
    let pump = line(#""type":"pump",\#(volume)"#, id: past)
    let added = line(#""type":"pumpAmount","stop":"\#(past)",\#(volume)"#)
    #expect(try count([amount]) == .some)
    #expect(try count([amount, ended, conflict]) == .some)
    #expect(try count([amount, ended, edit(start, seeing: start), added, pump]) == .count(2))
  }

  @Test func unknownSchemasPreventExactCountsEvenWithFamiliarKeys() throws {
    let root = line(#""type":"diaper","diaper":"future""#)
    for unknown in [
      line(#""type":"future","entry":"\#(UUID())""#),
      root.replacingOccurrences(of: #""v":2"#, with: #""v":3"#),
      #"{"id":"\#(UUID())","date":1,"kind":{"future":{}}}"#,
    ] {
      #expect(try count([unknown]) == .some)
      #expect(try count([root, unknown]) == .some)
    }
  }

  @Test func excludesDeletesUnlessUnreadableCorrectionCouldUndoThem() throws {
    let entry = UUID()
    let delete = UUID()
    let root = line(#""type":"diaper","diaper":"future""#, id: entry)
    let removed = line(
      #""type":"correction","entry":"\#(entry)","observed":["\#(entry)"],"replacement":null"#,
      id: delete)
    #expect(try count([root, removed]) == .none)
    #expect(try count([root, edit(entry, seeing: entry), removed]) == .none)
    #expect(try count([edit(entry, seeing: delete), removed, root]) == .count(1))

    let readable = line(#""type":"diaper","diaper":"wet""#, id: entry)
    let restore = line(
      """
      "type":"correction","entry":"\(entry)","observed":["\(delete)"],\
      "replacement":{"kind":"diaper","at":1,"diaper":"wet"}
      """)
    #expect(try count([readable, edit(entry, seeing: entry), removed]) == .none)
    #expect(try count([readable, edit(entry, seeing: entry), removed, restore]) == .count(1))
    let again = UUID()
    let removedAgain = removed.replacingOccurrences(
      of: delete.uuidString.lowercased(), with: again.uuidString.lowercased())
    let twice = [readable, removed, restore, removedAgain]
    #expect(try count(twice + [edit(entry, seeing: entry)]) == .none)
    #expect(try count(twice + [edit(entry, seeing: again)]) == .count(1))
  }

  @Test func catchUpAndFileRecoveryRefreshWithoutChangingReadableEvents() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let event = CareEvent(kind: .diaper(.wet))
      try await journal.append(event)
      let initial = try await journal.loadWithNewerEntries()
      #expect(initial.newerEntries == .none)
      let update = edit(event.id, seeing: event.id)
      #expect(try await journal.merge([update, update]).unknownKept == 1)
      let result = try await journal.loadWithNewerEntries(recovering: event)
      #expect(result.events == initial.events)
      #expect(result.newerEntries == .count(1))
      let bytes = try Data(contentsOf: url)
      let reopened = Journal(url: url)
      #expect(try await reopened.loadWithNewerEntries().newerEntries == .count(1))
      await #expect(throws: JournalError.unsupportedHistory) { try await reopened.restore([]) }
      #expect(try Data(contentsOf: url) == bytes)
      #expect(try await reopened.loadWithNewerEntries().newerEntries == .count(1))

      try await withJournalFile { restoredURL in
        let restored = Journal(url: restoredURL)
        try await restored.prepareFile()
        try bytes.write(to: restoredURL)
        #expect(try await restored.loadWithNewerEntries().newerEntries == .count(1))
        let decoded = try #require(String(data: bytes, encoding: .utf8)).replacingOccurrences(
          of: #""kind":"future""#, with: #""kind":"diaper","at":1,"diaper":"wet""#)
        try Data(decoded.utf8).write(to: restoredURL)
        let refreshed = try await restored.loadWithNewerEntries()
        #expect(refreshed.newerEntries == .none)
        #expect(refreshed.events.count == 2)
      }
    }
  }
}
