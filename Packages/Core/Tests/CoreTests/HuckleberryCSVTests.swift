import Foundation
import Testing

@testable import Core

struct HuckleberryCSVTests {
  private let header =
    "Type,Start,End,Duration,Start Condition,Start Location,End Condition,Notes,Logged By"
  private let start = "2026-01-05 10:00"
  private let end = "2026-01-05 10:15"

  private func parse(_ rows: String..., timeZone: TimeZone = .gmt) throws -> HuckleberryFile {
    try HuckleberryCSV.parse(
      Data(([header] + rows).joined(separator: "\n").utf8), timeZone: timeZone)
  }

  private func events(in file: HuckleberryFile, kind: ImportKind) -> [CareEvent] {
    file.entries.filter { $0.kind == kind }.flatMap(\.events)
  }

  @Test func keepsVolumeUnitsAndStoresImportedWeightInGrams() throws {
    let file = try parse(
      "Feed,\(start),,,Formula,Bottle,3.5oz,,",
      "Feed,\(start),,,Breast Milk,Bottle,90ml,,",
      "Pump,\(start),,,4oz,,,,",
      "Pump,\(start),\(end),00:15,120ml,,120ml,,",
      "Growth,\(start),,,7.85lbs.oz,,,,"
    )
    let bottles = events(in: file, kind: .bottle)
    let pumps = events(in: file, kind: .pump)
    let weight = try #require(events(in: file, kind: .weight).first)
    #expect(file.entries.count == 5)
    #expect(
      bottles.contains {
        $0.kind == .bottle(amount: Volume(value: 3.5, unit: .fluidOunces), milk: .formula)
      })
    #expect(
      bottles.contains {
        $0.kind == .bottle(amount: Volume(value: 90, unit: .milliliters), milk: .breastMilk)
      })
    guard case .growth(let measurement) = weight.kind else {
      Issue.record("Expected a growth event")
      return
    }
    let value = try #require(measurement.weight)
    #expect(value.unit == .grams)
    #expect(value.value == Weight(value: 7.85, unit: .pounds).value(in: .grams))
    let instant = try #require(
      pumps.first { $0.kind == .pump(amount: Volume(value: 4, unit: .fluidOunces), duration: nil) })
    let session = try #require(
      pumps.first {
        $0.kind == .pump(amount: Volume(value: 120, unit: .milliliters), duration: 900)
      })
    #expect(instant.date == weight.date)
    #expect(session.date == weight.date.addingTimeInterval(900))
  }

  @Test func mapsDiapersAndCountsDroppedDetailsOnlyOncePerDistinctRow() throws {
    let mixed = "Diaper,\(start),,yellow,Loose,,\"Both, pee:medium poo:small\",,"
    let file = try parse(
      mixed, "Diaper,\(start),,,,,Pee:large,,", "Diaper,\(start),,,,,Poo:small,,", mixed)
    let diapers = events(in: file, kind: .diaper).map(\.kind)
    #expect(diapers.count == 3)
    #expect(diapers.contains(.diaper(.wet)))
    #expect(diapers.contains(.diaper(.mixed)))
    #expect(diapers.contains(.diaper(.dirty)))
    #expect(file.duplicateRows == 1)
    #expect(file.diaperSizes == 3 && file.diaperColors == 1 && file.diaperConsistencies == 1)
  }

  @Test func mapsFinishedNursingSidesAndSkipsRunningFeeds() throws {
    let running = "Feed,\(start),,,00:03R,Breast,,Sample note,"
    let file = try parse(
      "Feed,\(start),\(end),00:15,00:15L,Breast,,,",
      "Feed,\(start),\(end),00:15,00:00L,Breast,00:15R,,",
      "Feed,\(start),\(end),00:15,00:12R,Breast,00:03L,,",
      running, running
    )
    #expect(file.runningFeeds == 1 && file.duplicateRows == 1)
    #expect(events(in: file, kind: .note).map(\.kind) == [.note("Sample note")])
    let sessions = file.entries.filter { $0.kind == .nursing }
    let starts = sessions.compactMap { $0.events.first?.kind }
    #expect(starts.contains(.nursingStart(side: .left)))
    #expect(starts.contains(.nursingStart(side: .right)))
    #expect(starts.contains(.nursingStart(side: .both)))
    #expect(sessions.count == 3)
    for session in sessions {
      try #require(session.events.count == 2)
      let first = session.events[0]
      let last = session.events[1]
      #expect(last.id != first.id && last.kind == .nursingStop(startID: first.id))
      #expect(last.date.timeIntervalSince(first.date) == 900)
    }
  }

  @Test func readsBOMEscapedQuotesEmbeddedNewlinesAndCRLF() throws {
    let csv =
      "\u{FEFF}" + header
      + "\r\nPump,\(start),\(end),00:15,120ml,,,\"First, \"\"example\"\"\nsecond line\",\r\n"
    let file = try HuckleberryCSV.parse(Data(csv.utf8), timeZone: .gmt)
    let note = try #require(events(in: file, kind: .note).first)
    let pump = try #require(events(in: file, kind: .pump).first)
    #expect(note.kind == .note("First, \"example\"\nsecond line"))
    #expect(note.date == pump.date.addingTimeInterval(-900))
  }

  @Test func reportsUnknownHeaderAndBadPhysicalLineWithoutReturningPartialData() throws {
    #expect(throws: HuckleberryError.unknownHeader) {
      try HuckleberryCSV.parse(
        Data(header.replacingOccurrences(of: "Start Location", with: "Location").utf8),
        timeZone: .gmt)
    }
    let multiline = "Diaper,\(start),,,,,Pee:small,\"example\nnote\","
    for broken in [
      "Diaper,\(start),,,,,Pee:small,",
      "Diaper,\(start),,,,,Pee:small,un\"quoted,",
      "Diaper,\(start),,,,,Pee:small,\"unterminated,",
      "Diaper,\(start),,,,,Pee:small,\"closed\"junk,",
    ] {
      #expect(throws: HuckleberryError.malformed(line: 4)) { try parse(multiline, broken) }
    }
  }

  @Test func rejectsInvalidDatesValuesAndContradictoryRows() {
    for row in [
      "Sleep,\(start),,,,,,,",
      "Diaper,2026-02-30 12:00,,,,,Pee:large,,",
      "Feed,\(start),,,Formula,Bottle,3cups,,",
      "Feed,\(start),,,Other,Bottle,3oz,,",
      "Growth,\(start),,,-2lbs.oz,,,,",
      "Pump,\(start),\(end),00:15,4oz,,5oz,,",
      "Pump,\(end),\(start),00:15,4oz,,,,",
      "Pump,\(start),\(end),00:14,4oz,,,,",
      "Feed,\(start),\(end),00:15,00:12R,Breast,00:04L,,",
      "Feed,\(start),\(end),00:15,00:12Z,Breast,00:03L,,",
    ] {
      #expect(throws: HuckleberryError.malformed(line: 2)) { try parse(row) }
    }
  }

  @Test func selectsEarlierFallBackInstantAndRejectsSpringGap() throws {
    let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let repeated = try parse("Diaper,2026-11-01 01:30,,,,,Pee:large,,", timeZone: zone)
    let event = try #require(events(in: repeated, kind: .diaper).first)
    #expect(event.date == (try Date("2026-11-01T08:30:00Z", strategy: .iso8601)))
    #expect(throws: HuckleberryError.malformed(line: 2)) {
      try parse("Diaper,2026-03-08 02:30,,,,,Pee:large,,", timeZone: zone)
    }
  }

  @Test func rejectsOversizeInputIncludingDuplicateRecords() {
    #expect(throws: HuckleberryError.tooLarge) {
      try HuckleberryCSV.parse(Data(repeating: 0, count: 5 * 1024 * 1024 + 1), timeZone: .gmt)
    }
    let csv = header + String(repeating: "\nPump,\(start),,,1ml,,,,", count: 100_001)
    #expect(throws: HuckleberryError.tooLarge) {
      try HuckleberryCSV.parse(Data(csv.utf8), timeZone: .gmt)
    }
  }

  @Test func eventIDsSurviveReorderingQuotingAndDuplicateRows() throws {
    let first = "Feed,\(start),\(end),00:15,00:15R,Breast,,Sample,"
    let second = "Diaper,\(start),,,,,Pee:large,,"
    let quoted = second.replacingOccurrences(of: "Pee:large", with: "\"Pee:large\"")
    let original = try parse(first, second)
    let reordered = try parse(quoted, first, second)
    let expected = original.entries.flatMap(\.events)
    let actual = reordered.entries.flatMap(\.events)
    #expect(reordered.duplicateRows == 1 && actual.count == 4)
    #expect(Set(expected.map(\.id)).count == 4)
    #expect(expected.allSatisfy(actual.contains))
  }

  @Test func persistentIDMatchesIndependentLengthPrefixedSHA256Vectors() {
    let fields = ["", "α,β", String(repeating: "x", count: 65)]
    #expect(
      HuckleberryID.make(fields: fields, role: "event").uuidString
        == "2FEB2FF9-EF45-8792-B77A-B8D7530A3094")
    #expect(
      HuckleberryID.make(fields: [String(repeating: "a", count: 16)], role: "note").uuidString
        == "203EDE8C-8001-8904-B703-F62F1FFEC093")
    let first = HuckleberryID.make(fields: ["ab", "c"], role: "event")
    #expect(first != HuckleberryID.make(fields: ["a", "bc"], role: "event"))
    #expect(first != HuckleberryID.make(fields: ["ab", "c"], role: "note"))
  }
}
