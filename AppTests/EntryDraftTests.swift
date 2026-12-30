import Core
import Foundation
import Testing

/// The editor starts from the saved entry: what it leaves out here is gone with the next save.
struct EntryDraftTests {
  private static let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private static let amount = Volume(value: 90, unit: .milliliters)

  @Test(arguments: [
    Entry.bottle(date: date, amount: amount, milk: .formula), .diaper(date: date, kind: .mixed),
    .nursing(start: date, end: date + 600, side: .left), .note(date: date, text: "Slept well"),
    .pump(end: date, amount: amount, duration: 900), .pump(end: date, amount: nil, duration: nil),
  ])
  func openingAnEntryChangesNothing(_ entry: Entry) {
    #expect(EntryDraft(entry).replacement == entry)
  }

  @Test func oneChangedFieldKeepsTheOthers() {
    var note = EntryDraft(.note(date: Self.date, text: "Slept well"))
    note.note += " after lunch"
    #expect(note.replacement == .note(date: Self.date, text: "Slept well after lunch"))

    var pump = EntryDraft(.pump(end: Self.date, amount: Self.amount, duration: 900))
    pump.amount.setText("120", locale: .current)
    let more = Volume(value: 120, unit: .milliliters)
    #expect(pump.replacement == .pump(end: Self.date, amount: more, duration: 900))
    pump.date -= 60
    #expect(pump.replacement == .pump(end: Self.date, amount: more, duration: 960))

    var bottle = EntryDraft(.bottle(date: Self.date, amount: Self.amount, milk: .formula))
    bottle.date -= 60
    #expect(
      bottle.replacement == .bottle(date: Self.date - 60, amount: Self.amount, milk: .formula))

    var nursing = EntryDraft(.nursing(start: Self.date, end: Self.date + 600, side: .left))
    nursing.nursingSelection = .side(.right)
    #expect(
      nursing.replacement == .nursing(start: Self.date, end: Self.date + 600, side: .right))
  }
}
