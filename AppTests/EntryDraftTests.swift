import Core
import Foundation
import Testing

/// The drawer starts from the saved entry: what it leaves out here is gone with the next save.
struct EntryDraftTests {
  private static let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private static let amount = Volume(value: 90, unit: .milliliters)

  @Test(arguments: [
    Entry.bottle(date: date, amount: amount, milk: .formula), .diaper(date: date, kind: .mixed),
    .nursing(start: date, end: date + 600, side: .left), .note(date: date, text: "Slept well"),
    .pump(end: date, amount: amount, duration: 900), .pump(end: date, amount: nil, duration: nil),
  ])
  func openingAnEntryChangesNothing(_ entry: Entry) {
    let draft = Self.draft(entry)
    #expect(draft.replacement == entry)
    #expect(!draft.isChanged)
  }

  private static func draft(_ entry: Entry) -> EntryDraft {
    EntryDraft(TimelineEntry(id: UUID(), value: entry))
  }

  @Test func oneChangedFieldKeepsTheOthers() {
    var note = Self.draft(.note(date: Self.date, text: "Slept well"))
    note.note += " after lunch"
    #expect(note.replacement == .note(date: Self.date, text: "Slept well after lunch"))

    var pump = Self.draft(.pump(end: Self.date, amount: Self.amount, duration: 900))
    pump.amount.setText("120", locale: .current)
    let more = Volume(value: 120, unit: .milliliters)
    #expect(pump.replacement == .pump(end: Self.date, amount: more, duration: 900))
    pump.minutes = 16
    #expect(pump.replacement == .pump(end: Self.date + 60, amount: more, duration: 960))
    pump.minutes = 15
    #expect(pump.replacement == .pump(end: Self.date, amount: more, duration: 900))

    var bottle = Self.draft(.bottle(date: Self.date, amount: Self.amount, milk: .formula))
    bottle.date -= 60
    #expect(
      bottle.replacement == .bottle(date: Self.date - 60, amount: Self.amount, milk: .formula))

    var nursing = Self.draft(.nursing(start: Self.date, end: Self.date + 600, side: .left))
    nursing.tapSide(.right)
    #expect(
      nursing.replacement == .nursing(start: Self.date, end: Self.date + 600, side: .right))
  }

  @Test func aDurationKeepsItsSecondsAndOnlyMovesTheEnd() {
    var pump = Self.draft(.pump(end: Self.date, amount: nil, duration: 7234))
    let start = Self.date - 7234
    #expect(pump.minutes == 120)
    #expect(pump.date == start)
    pump.date -= 300
    #expect(pump.replacement == .pump(end: Self.date - 300, amount: nil, duration: 7234))
    pump.minutes = 119
    #expect(pump.replacement == .pump(end: start - 300 + 7140, amount: nil, duration: 7140))
    #expect(pump.replacement.date == start - 300)
    pump.minutes = nil
    #expect(pump.replacement == .pump(end: start - 300, amount: nil, duration: nil))
    pump.date += 300
    pump.minutes = 120
    #expect(!pump.isChanged)
  }

  @Test func aPumpWithoutALengthIsItsStart() {
    var pump = Self.draft(.pump(end: Self.date, amount: nil, duration: nil))
    pump.date -= 300
    #expect(pump.replacement == .pump(end: Self.date - 300, amount: nil, duration: nil))
    pump.minutes = 10
    #expect(pump.replacement == .pump(end: Self.date + 300, amount: nil, duration: 600))
  }

  @Test func aFirstEndIsNowAndARecordedOneComesBack() {
    let now = Self.date + 1200
    var running = Self.draft(.nursing(start: Self.date, end: nil, side: .left))
    running.setRunning(false, now: now)
    #expect(running.replacement == .nursing(start: Self.date, end: now, side: .left))
    var ended = Self.draft(.nursing(start: Self.date, end: Self.date + 600, side: .left))
    ended.setRunning(true, now: now)
    #expect(ended.replacement == .nursing(start: Self.date, end: nil, side: .left))
    ended.setRunning(false, now: now)
    #expect(!ended.isChanged)
  }
}
