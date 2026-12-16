import Core
import Foundation
import Testing

struct WidgetSnapshotTests {
  private let midnight = Date(timeIntervalSince1970: 86_400)

  @Test(arguments: [false, true])
  func noCareTimesWithoutEntries(includeOrphanStop: Bool) {
    let stop = CareEvent(date: midnight, kind: .nursingStop(startID: UUID()))
    let snapshot = WidgetSnapshot(
      summary: Summary(events: includeOrphanStop ? [stop] : []), generatedAt: midnight)
    #expect(snapshot.runningFeedStart == nil)
    #expect(snapshot.lastFeedStart == nil)
    #expect(snapshot.lastDiaper == nil)
    #expect(snapshot.generatedAt == midnight)
  }

  @Test func runningFeedAndDiaperSurviveMidnight() {
    let diaper = CareEvent(date: midnight.addingTimeInterval(-3600), kind: .diaper(.mixed))
    let nursing = CareEvent(date: midnight.addingTimeInterval(-600), kind: .nursingStart(side: nil))
    let snapshot = WidgetSnapshot(
      summary: Summary(events: [diaper, nursing]), generatedAt: midnight)
    #expect(snapshot.runningFeedStart == nursing.date)
    #expect(snapshot.lastFeedStart == nursing.date)
    #expect(snapshot.lastDiaper == diaper.date)
  }

  @Test(arguments: [false, true])
  func stoppedFeedUsesLatestStartNotStop(bottleIsLater: Bool) {
    let nursing = CareEvent(date: midnight, kind: .nursingStart(side: .left))
    let bottle = CareEvent(
      date: midnight.addingTimeInterval(bottleIsLater ? 300 : -300), kind: .bottle(amount: nil))
    let stop = CareEvent(
      date: midnight.addingTimeInterval(600), kind: .nursingStop(startID: nursing.id))
    let snapshot = WidgetSnapshot(
      summary: Summary(events: [nursing, bottle, stop]), generatedAt: stop.date)
    #expect(snapshot.runningFeedStart == nil)
    #expect(snapshot.lastFeedStart == (bottleIsLater ? bottle.date : nursing.date))
  }

  @Test func encodedSnapshotContainsOnlyAllowedDates() throws {
    let nursing = CareEvent(date: midnight, kind: .nursingStart(side: .right))
    let bottle = CareEvent(
      date: midnight.addingTimeInterval(60),
      kind: .bottle(amount: .init(value: 20, unit: .milliliters), milk: .formula))
    let diaper = CareEvent(date: midnight.addingTimeInterval(120), kind: .diaper(.wet))
    let generatedAt = midnight.addingTimeInterval(180)
    let note = CareEvent(date: generatedAt, kind: .note("Synthetic checkup"))
    let growth = CareEvent(
      date: generatedAt, kind: .growth(.init(length: .init(value: 52, unit: .centimeters))))
    let edit = CareEvent(
      kind: .correction(entryID: note.id, replacement: .note(date: note.date, text: "Revised note"))
    )
    let pump = CareEvent(
      date: generatedAt, kind: .pump(amount: .init(value: 75, unit: .milliliters), duration: 60))
    let summary = Summary(events: [nursing, bottle, diaper, pump, note, growth, edit])
    let snapshot = WidgetSnapshot(summary: summary, generatedAt: generatedAt)
    let data = try JSONEncoder().encode(snapshot)
    let decoder = JSONDecoder()
    let dates = try decoder.decode([String: Date].self, from: data)
    #expect(
      dates == [
        "runningFeedStart": nursing.date, "lastFeedStart": bottle.date,
        "lastDiaper": diaper.date, "generatedAt": generatedAt,
      ])
    #expect(try decoder.decode(WidgetSnapshot.self, from: data) == snapshot)
  }
}
