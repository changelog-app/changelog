import Foundation
import Testing

@testable import Core

struct BackupTests {
  @Test func roundTripWholeJournalAndRestoreTwice() async throws {
    try await withJournalFile { source in
      let journal = Journal(url: source)
      let date = Date(timeIntervalSince1970: 123)
      var index = 0.0
      func event(_ kind: CareEvent.Kind) -> CareEvent {
        defer { index += 1 }
        return CareEvent(date: date.addingTimeInterval(index), kind: kind)
      }
      let amount = Volume(value: 2, unit: .fluidOunces)
      let nursing = event(.nursingStart(side: .left))
      let side = event(.nursingSwitch(startID: nursing.id, side: .right))
      let stop = event(.nursingStop(startID: nursing.id))
      let undo = event(.stopUndone(stopID: stop.id))
      let restop = event(.nursingStop(startID: nursing.id))
      let pump = event(.pumpStart)
      let pumpStop = event(.pumpStop(startID: pump.id))
      let note = event(.note("Sample note"))
      let events = [
        nursing, side, stop, undo, restop, pump, pumpStop, note,
        event(.pumpAmount(stopID: pumpStop.id, amount: amount)),
        event(.pump(amount: amount, duration: nil)), event(.bottle(amount: amount, milk: .formula)),
        event(.diaper(.wet)),
        event(.growth(GrowthMeasurement(weight: Weight(value: 4, unit: .kilograms)))),
        event(.correction(entryID: note.id, replacement: nil)),
      ]
      for entry in events { try await journal.append(entry) }
      let file = try Backup(
        events: await journal.eventsForBackup(), volumeUnit: .fluidOunces, growthUnits: .imperial
      ).encoded()
      let preview = try Backup.decode(file)
      #expect(preview.events == events)
      #expect(preview.firstDate == events.first?.date)
      #expect(preview.lastDate == events.last?.date)
      #expect(preview.volumeUnit == .fluidOunces && preview.growthUnits == .imperial)
      try await withJournalFile { destination async throws in
        let target = Journal(url: destination)
        #expect(try await target.restore(preview.events) == events.count)
        #expect(try await Journal(url: destination).load() == events)
        #expect(try Data(contentsOf: source) == Data(contentsOf: destination))
        #expect(try await target.restore(Backup.decode(file).events) == 0)
        #expect(try Data(contentsOf: source) == Data(contentsOf: destination))
      }
    }
  }

  @Test func invalidFilesNeverYieldAPreview() throws {
    let event = CareEvent(kind: .diaper(.wet))
    let data = try Backup(events: [event], volumeUnit: .milliliters, growthUnits: .metric).encoded()
    let json = try #require(String(data: data, encoding: .utf8))
    for (bad, error): (String, BackupError) in [
      (String(json.dropLast()), .invalidFile),
      (json.replacingOccurrences(of: "changelog-backup", with: "other"), .invalidFile),
      (json.replacingOccurrences(of: "\"version\":1", with: "\"version\":2"), .unsupportedVersion),
      (
        json.replacingOccurrences(of: "\"type\":\"diaper\"", with: "\"type\":\"other\""),
        .invalidFile
      ),
      (json.replacingOccurrences(of: "\"milliliters\"", with: "\"unknown\""), .invalidFile),
      (json.replacingOccurrences(of: "metric", with: "unknown"), .invalidFile),
      (String(json.dropLast()) + ",\n}", .invalidFile),
    ] {
      #expect(throws: error) { try Backup.decode(Data(bad.utf8)) }
    }
    var obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let entries = try #require(obj["events"] as? [[String: Any]])
    obj["events"] = entries + entries
    let duplicate = try JSONSerialization.data(withJSONObject: obj)
    #expect(throws: BackupError.invalidFile) { try Backup.decode(duplicate) }
  }

  @Test func legacyPrecisionSurvivesTransfer() async throws {
    let json = """
      {"date":1.00025,"id":"00000000-0000-4000-8000-000000000001","kind":{"note":{"_0":"Sample"}}}
      """
    let event = try JSONDecoder().decode(CareEvent.self, from: Data(json.utf8))
    let file = try Backup(events: [event], volumeUnit: .milliliters, growthUnits: .metric).encoded()
    try await withJournalFile { destination in
      _ = try await Journal(url: destination).restore(Backup.decode(file).events)
      #expect(try await Journal(url: destination).load() == [event])
    }
  }

  @Test func legacyNoteAtLineLimitStillRestores() async throws {
    let text = String(repeating: "👨‍👩‍👧‍👦", count: 160)
    let id = "00000000-0000-4000-8000-000000000001"
    let legacy = #"{"date":5,"id":"\#(id)","kind":{"note":{"_0":"\#(text)"}}}"#
    try await withJournalFile { source in
      let journal = Journal(url: source)
      _ = try await journal.load()
      try Data((legacy + "\n").utf8).write(to: source)
      let events = try await journal.eventsForBackup()
      let backup = Backup(events: events, volumeUnit: .milliliters, growthUnits: .metric)
      let decoded = try Backup.decode(backup.encoded())
      try await withJournalFile { destination async throws in
        let target = Journal(url: destination)
        #expect(try await target.restore(decoded.events) == 1)
        #expect(try await target.load() == events)
      }
    }
  }

  @Test func largeHistoryRoundTripsWithoutAnImportOnlyLimit() async throws {
    let events = (0..<2_000).map {
      CareEvent(date: Date(timeIntervalSince1970: Double($0)), kind: .diaper(.mixed))
    }
    let file = try Backup(events: events, volumeUnit: .milliliters, growthUnits: .metric).encoded()
    try await withJournalFile { url async throws in
      let journal = Journal(url: url)
      #expect(try await journal.restore(Backup.decode(file).events) == events.count)
      #expect(try await journal.load() == events)
    }
  }
}
