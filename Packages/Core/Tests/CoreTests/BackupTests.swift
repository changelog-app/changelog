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
      for entry in events { try await journal.appendUnchecked(entry) }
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
      (json.replacingOccurrences(of: "\"version\":2", with: "\"version\":4"), .unsupportedVersion),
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

  @Test func birthDetailsComeBackOnlyToAPhoneThatNeverHadAny() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let birth = try #require(BirthDate(text: "2026-08-06"))
      func backup() async throws -> (Backup, version: Int?) {
        let data = try Backup(
          events: [], volumeUnit: .milliliters, growthUnits: .metric,
          birthDetails: await journal.birthDetails().details
        ).encoded()
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (try Backup.decode(data), json?["version"] as? Int)
      }
      #expect(try await backup().version == 2)
      try await journal.changeBirthDetails(.birthDate(birth))
      try await journal.changeBirthDetails(.sex(.female))
      let (full, version) = try await backup()
      #expect(version == 3)
      #expect(full.birthDetails.values == BirthDetailValues(birthDate: birth, sex: .female))

      try await journal.changeBirthDetails(.birthDate(nil))
      try await journal.changeBirthDetails(.sex(nil))
      #expect(try await !journal.restoreBirthDetails(full.birthDetails))
      #expect(try await journal.birthDetails().details.values.isEmpty, "A removed value is back")

      // The removals travel too.
      let removed = try await backup().0
      #expect(removed.birthDetails.values.isEmpty)
      func phone(_ name: String) -> Journal {
        Journal(url: url.deletingLastPathComponent().appending(path: "\(name)/events.jsonl"))
      }
      let (second, third) = (phone("second"), phone("third"))
      #expect(try await second.restoreBirthDetails(removed.birthDetails))
      #expect(try await !second.restoreBirthDetails(full.birthDetails))
      #expect(try await third.restoreBirthDetails(full.birthDetails))
      #expect(try await third.birthDetails().details == full.birthDetails)
    }
  }

  @Test func v1GrowthRestoresAsStoredAndV2PreservesMixedUnits() async throws {
    let legacy = """
      {"format":"changelog-backup","version":1,"exportedAt":0,"volumeUnit":"milliliters",\
      "growthUnits":"imperial","events":[{"v":2,"id":"00000000-0000-4000-8000-000000000001",\
      "at":978307200000,"by":null,"hlc":[978307200001,3],"type":"growth","measurement":{\
      "weight":{"unit":"kilograms","value":4.2},"length":{"unit":"inches","value":9.5}}}]}
      """
    let old = try Backup.decode(Data(legacy.utf8))
    try await withJournalFile { url in
      let journal = Journal(url: url)
      #expect(try await journal.restore(old.events) == 1)
      let stored = try String(contentsOf: url, encoding: .utf8)
      #expect(stored.contains(#""unit":"kilograms""#) && stored.contains(#""unit":"inches""#))
      let fresh = CareEvent(kind: .growth(.init(weight: .init(value: 2, unit: .kilograms))))
      try await journal.append(fresh)
      let export = Backup(
        events: try await journal.eventsForBackup(), volumeUnit: old.volumeUnit,
        growthUnits: old.growthUnits)
      let bytes = try export.encoded()
      let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
      #expect(json["version"] as? Int == 2)
      let decoded = try Backup.decode(bytes)
      #expect(decoded.events.prefix(1).elementsEqual(old.events, by: CareEvent.sameRecord))
      #expect(decoded.events.count == 2 && decoded.events.last == fresh)
      #expect(decoded.growthUnits == .imperial)
      #expect(try await journal.restore(decoded.events) == 0)
      #expect(try await journal.restore(old.events) == 0)

      let before = try Data(contentsOf: url)
      let inGrams = legacy.replacingOccurrences(
        of: #""kilograms","value":4.2"#, with: #""grams","value":4200"#)
      #expect(try await journal.restore(Backup.decode(Data(inGrams.utf8)).events) == 0)
      for weight in [#""grams","value":4201"#, #""kilograms","value":4.200000000000001"#] {
        let different = legacy.replacingOccurrences(of: #""kilograms","value":4.2"#, with: weight)
        await #expect(throws: JournalError.restoreConflict) {
          try await journal.restore(Backup.decode(Data(different.utf8)).events)
        }
      }
      #expect(try Data(contentsOf: url) == before)
    }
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

  @Test(arguments: [false, true])
  func restoreAndImportLeaveExistingLegacyGrowthUntouched(importCSV: Bool) async throws {
    let legacy = Data(
      """
      {"date":1,"id":"00000000-0000-4000-8000-000000000001",\
      "kind":{"growth":{"_0":{"weight":{"unit":"kilograms","value":4.2}}}}}

      """.utf8)
    try await withJournalFile { url in
      let journal = Journal(url: url)
      try await journal.prepareDirectory()
      try Journal.createEmptyFile(at: url)
      try legacy.write(to: url)
      if importCSV {
        let csv = """
          Type,Start,End,Duration,Start Condition,Start Location,End Condition,Notes,Logged By
          Diaper,2026-01-05 15:20,,,,,Pee:large,,
          """
        let file = try HuckleberryCSV.parse(Data(csv.utf8), timeZone: .gmt)
        let preview = try await journal.previewImport(file)
        #expect(try Data(contentsOf: url) == legacy)
        #expect(try await journal.confirmImport(preview) == 1)
      } else {
        #expect(try await journal.restore([CareEvent(kind: .note("Synthetic"))]) == 1)
      }
      #expect(try Data(contentsOf: url).starts(with: legacy))
      let siblings = try FileManager.default.contentsOfDirectory(
        at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
      #expect(!siblings.contains { $0.lastPathComponent.hasPrefix(Journal.growthCopyPrefix) })
    }
  }

  @Test func restoringOldGrowthPreservesWeightsThatOverflowInGrams() async throws {
    let root = "00000000-0000-4000-8000-000000000001"
    let edit = "00000000-0000-4000-8000-000000000002"
    let legacy = """
      {"format":"changelog-backup","version":1,"exportedAt":0,"volumeUnit":"milliliters",\
      "growthUnits":"metric","events":[{"v":2,"id":"\(root)","at":100,"by":null,"hlc":[100,0],\
      "type":"growth","measurement":{"weight":{"unit":"kilograms","value":1e306}}},\
      {"v":2,"id":"\(edit)","at":101,"by":null,"hlc":[101,0],"type":"correction","entry":"\(root)",\
      "observed":["\(root)"],"replacement":{"kind":"growth","at":100,\
      "measurement":{"weight":{"unit":"kilograms","value":2e306}}}}]}
      """
    let old = try Backup.decode(Data(legacy.utf8))
    try await withJournalFile { url in
      let journal = Journal(url: url)
      #expect(try await journal.restore(old.events) == 2)
      let reopened = try await Journal(url: url).eventsForBackup()
      #expect(reopened.elementsEqual(old.events, by: CareEvent.sameRecord))
      guard case .growth(_, let measurement)? = Timeline(events: reopened).entries.first?.value
      else {
        Issue.record("Expected restored growth correction")
        return
      }
      #expect(measurement.weight?.unit == .kilograms && measurement.weight?.value == 2e306)
      let copy = Backup(events: reopened, volumeUnit: old.volumeUnit, growthUnits: old.growthUnits)
      #expect(try await journal.restore(Backup.decode(copy.encoded()).events) == 0)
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
