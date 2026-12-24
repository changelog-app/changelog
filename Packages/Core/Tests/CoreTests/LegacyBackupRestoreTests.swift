import Foundation
import Testing

@testable import Core

struct LegacyBackupRestoreTests {
  @Test func oldCSVBackupRestoresEditsAndLegacyUndoAfterReimport() async throws {
    let csv = """
      Type,Start,End,Duration,Start Condition,Start Location,End Condition,Notes,Logged By
      Feed,2026-01-05 10:00,2026-01-05 10:15,00:15,00:15L,Breast,,,
      Growth,2026-01-05 10:00,,,7.85lbs.oz,,,,
      Diaper,2026-01-05 15:20,,,,,Pee:large,,
      """
    let input = try HuckleberryCSV.parse(Data(csv.utf8), timeZone: .gmt)
    let feed = try #require(input.entries.first { $0.kind == .nursing })
    let start = try #require(feed.events.first)
    let stop = try #require(feed.events.last)
    let growth = try #require(input.entries.first { $0.kind == .weight }?.events.first)
    let diaper = try #require(input.entries.first { $0.kind == .diaper }?.events.first)
    let backup = try oldBackup(start: start, stop: stop, growth: growth, diaper: diaper)
    try await withJournalFile { url in
      let phone = Journal(url: url, now: { Date(timeIntervalSince1970: 1_800_000_000) })
      #expect(try await phone.confirmImport(phone.previewImport(input)) == 3)
      let before = try await phone.load()
      #expect(try await phone.restore(backup.events) == 3)
      let result = try await phone.load()
      let timeline = Timeline(events: result)
      #expect(result.count == 7)
      #expect(timeline.session(start.id)?.end == stop.date)
      #expect(
        timeline.entries.first { $0.id == diaper.id }?.value
          == .diaper(date: diaper.date, kind: .dirty))
      #expect(result.first { $0.id == start.id }?.hlc == backup.events[0].hlc)
      #expect(result.first { $0.id == stop.id }?.hlc == backup.events[1].hlc)
      let savedGrowth = try #require(result.first { $0.id == growth.id })
      let originalGrowth = try #require(before.first { $0.id == growth.id })
      #expect(CareEvent.sameRecord(savedGrowth, originalGrowth))
      #expect(try await phone.restore(backup.events) == 0)
    }
  }

  private func oldBackup(
    start: CareEvent, stop: CareEvent, growth: CareEvent, diaper: CareEvent
  ) throws -> Backup {
    let startMs = try #require(CareEvent.milliseconds(start.date))
    let stopMs = try #require(CareEvent.milliseconds(stop.date))
    let diaperMs = try #require(CareEvent.milliseconds(diaper.date))
    let wall = diaperMs + 1_000
    let root = start.id.uuidString.lowercased()
    let old = """
      {"format":"changelog-backup","version":1,"exportedAt":0,"volumeUnit":"milliliters",
      "growthUnits":"metric","events":[
      {"v":2,"id":"\(root)","at":\(startMs),"by":null,"hlc":[\(wall),0],
      "type":"nursingStart","side":"left"},
      {"v":2,"id":"\(stop.id.uuidString.lowercased())","at":\(stopMs),"by":null,
      "hlc":[\(wall),1],"type":"nursingStop","start":"\(root)"},
      {"v":2,"id":"\(growth.id.uuidString.lowercased())","at":\(startMs),"by":null,
      "hlc":[\(wall),2],"type":"growth","measurement":{"weight":{"value":7.85,"unit":"pounds"}}},
      {"v":2,"id":"\(diaper.id.uuidString.lowercased())","at":\(diaperMs),"by":null,
      "hlc":[\(wall),3],"type":"diaper","diaper":"wet"},
      {"v":2,"id":"\(UUID().uuidString.lowercased())","at":\(wall),"by":null,"hlc":[\(wall),4],
      "type":"correction","entry":"\(root)","replacement":null,"observed":[]},
      {"v":2,"id":"\(UUID().uuidString.lowercased())","at":\(wall),"by":null,"hlc":[\(wall),5],
      "type":"correction","entry":"\(root)","observed":[],
      "replacement":{"kind":"nursing","start":\(startMs),"end":\(stopMs),"side":"left"}},
      {"v":2,"id":"\(UUID().uuidString.lowercased())","at":\(wall),"by":null,"hlc":[\(wall),6],
      "type":"correction","entry":"\(diaper.id.uuidString.lowercased())","observed":[],
      "replacement":{"kind":"diaper","at":\(diaperMs),"diaper":"dirty"}}
      ]}
      """
    return try Backup.decode(Data(old.utf8))
  }
}
