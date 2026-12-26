import Core
import Foundation
import Testing

struct EntryLogTitleTests {
  @Test func saveConfirmationsNameTheEntryWithoutStorageCopy() {
    let id = UUID()
    let amount = Volume(value: 120, unit: .milliliters)
    let examples: [(CareEvent.Kind, String)] = [
      (.bottle(amount: amount), "Bottle saved"),
      (.diaper(.wet), "Wet diaper saved"),
      (.diaper(.dirty), "Dirty diaper saved"),
      (.diaper(.mixed), "Mixed diaper saved"),
      (.nursingStart(side: nil), "Feed saved"),
      (.nursingSwitch(startID: id, side: .right), "Feed saved"),
      (.nursingStop(startID: id), "Feed saved"),
      (.growth(GrowthMeasurement(weight: Weight(value: 4, unit: .kilograms))), "Measurement saved"),
      (.note("Example note"), "Note saved"),
      (.pumpStart, "Pump saved"),
      (.pumpStop(startID: id), "Pump saved"),
      (.pump(amount: amount, duration: nil), "Pump saved"),
      (.pumpAmount(stopID: id, amount: amount), "Pump amount saved"),
      (.stopUndone(stopID: id), "Session resumed"),
      (.correction(entryID: id, replacement: nil), "Entry removed from Timeline"),
      (.correction(entryID: id, replacement: .diaper(date: .now, kind: .wet)), "Changes saved"),
    ]
    for (kind, title) in examples {
      let event = CareEvent(kind: kind)
      #expect(event.savedTitle == title)
      if case .stopUndone = kind { continue }
      #expect(event.saveAnnouncement(summary: nil, resumedNursing: false) == event.savedTitle)
    }
  }

  @Test func saveAnnouncementsDescribeContinuingAndResumedTimers() {
    let nursing = CareEvent(kind: .nursingStart(side: .left))
    let pump = CareEvent(kind: .pumpStart)
    let stopNursing = CareEvent(kind: .nursingStop(startID: nursing.id))
    let stopPump = CareEvent(kind: .pumpStop(startID: pump.id))
    let undo = CareEvent(kind: .stopUndone(stopID: stopNursing.id))

    #expect(
      stopPump.saveAnnouncement(summary: Summary(events: [nursing]), resumedNursing: false)
        == "Pumping stopped. Nursing continues.")
    #expect(
      stopNursing.saveAnnouncement(summary: Summary(events: [pump]), resumedNursing: false)
        == "Nursing stopped. Pumping continues.")
    #expect(undo.saveAnnouncement(summary: nil, resumedNursing: true) == "Nursing resumed")
    #expect(undo.saveAnnouncement(summary: nil, resumedNursing: false) == "Pumping resumed")
  }

  @Test(arguments: [(59.0, "under 1 min", "under 1 minute"), (60.0, "1min", "1 minute")])
  func completedEntriesUseShortDuration(seconds: TimeInterval, visible: String, spoken: String) {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    let end = start.addingTimeInterval(seconds)
    let nursing = Entry.nursing(start: start, end: end, side: .left)
    let pump = Entry.pump(end: end, amount: nil, duration: seconds)
    #expect(nursing.logTitle(in: .milliliters) == "Nursing, left, \(visible)")
    #expect(nursing.logTitle(in: .milliliters, spoken: true) == "Nursing, left, \(spoken)")
    #expect(pump.logTitle(in: .milliliters) == "Pump, \(visible)")
    #expect(pump.logTitle(in: .milliliters, spoken: true) == "Pump, \(spoken)")
  }

  @Test func completedEntriesUseCompactTitlesAndSpokenLabels() {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    let end = start.addingTimeInterval(7500)
    let nursing = Entry.nursing(start: start, end: end, side: nil)
    let pump = Entry.pump(end: end, amount: nil, duration: 7500)
    #expect(nursing.logTitle(in: .milliliters) == "Nursing, 2h 5min")
    #expect(nursing.logTitle(in: .milliliters, spoken: true) == "Nursing, 2 hours 5 minutes")
    #expect(pump.logTitle(in: .milliliters) == "Pump, 2h 5min")
    #expect(pump.logTitle(in: .milliliters, spoken: true) == "Pump, 2 hours 5 minutes")
  }

  @Test func backdatedSaveAnnouncementsUseTheLoggedTime() {
    let now = Date(timeIntervalSinceReferenceDate: 120_000)
    let end = now.addingTimeInterval(-900)
    let diaper = CareEvent(date: end, kind: .diaper(.wet))
    let feed = CareEvent(date: end.addingTimeInterval(-600), kind: .nursingStart(side: nil))
    #expect(
      diaper.saveAnnouncement(summary: nil, resumedNursing: false, now: now)
        == "Wet diaper saved, 15 minutes ago")
    #expect(
      feed.saveAnnouncement(summary: nil, resumedNursing: false, endedAt: end, now: now)
        == "Feed saved, 15 minutes ago")
  }

  @Test func historicalAmountsFollowCurrentUnitInVisualAndSpokenTitles() {
    let date = Date(timeIntervalSinceReferenceDate: 0)
    let bottle = Entry.bottle(
      date: date, amount: Volume(value: 120, unit: .milliliters), milk: .formula)
    #expect(bottle.logTitle(in: .fluidOunces) == "Bottle, \(4.06.formatted()) fl oz formula")
    #expect(bottle.logTitle(in: .milliliters) == "Bottle, \(120.formatted()) mL formula")

    let pump = Entry.pump(end: date, amount: Volume(value: 1, unit: .fluidOunces), duration: nil)
    #expect(
      pump.logTitle(in: .milliliters, spoken: true) == "Pump, \(29.6.formatted()) milliliters")
    #expect(pump.logTitle(in: .fluidOunces, spoken: true) == "Pump, \(1.formatted()) fluid ounce")
  }

  @Test func growthRoundsVisualAndSpokenTitlesInCurrentDisplayUnits() {
    let entry = Entry.growth(
      date: Date(timeIntervalSinceReferenceDate: 0),
      measurement: GrowthMeasurement(
        weight: Weight(value: 4.2, unit: .kilograms),
        length: Length(value: 9.5, unit: .inches)))
    for spoken in [false, true] {
      #expect(
        entry.logTitle(in: .milliliters, growthUnits: .metric, spoken: spoken)
          == "Weight \(4.2.formatted()) kg, Length \(24.13.formatted()) cm")
      #expect(
        entry.logTitle(in: .milliliters, growthUnits: .imperial, spoken: spoken)
          == "Weight \(9.26.formatted()) lb, Length \(9.5.formatted()) in")
    }
  }

  @Test func imperialMeasurementKeepsRecordedWeight() {
    let entry = Entry.growth(
      date: Date(timeIntervalSinceReferenceDate: 0),
      measurement: GrowthMeasurement(weight: Weight(value: 8.5, unit: .pounds)))
    #expect(
      entry.logTitle(in: .milliliters, growthUnits: .imperial) == "Weight \(8.5.formatted()) lb")
  }
}
