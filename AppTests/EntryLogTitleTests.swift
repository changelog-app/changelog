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
      #expect(event.saveAnnouncement() == event.savedTitle)
    }
  }

  @Test func undoneStopSaysNursingResumed() {
    #expect(CareEvent(kind: .stopUndone(stopID: UUID())).saveAnnouncement() == "Nursing resumed")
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
      diaper.saveAnnouncement(now: now)
        == "Wet diaper saved, 15 minutes ago")
    #expect(
      feed.saveAnnouncement(endedAt: end, now: now)
        == "Feed saved, 15 minutes ago")
    let pump = CareEvent(date: now - 300, kind: .pump(amount: nil, duration: 600))
    #expect(pump.saveAnnouncement(now: now) == "Pump saved, started 15 minutes ago")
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

  private func growth(_ weight: Weight, _ length: Length? = nil) -> Entry {
    .growth(
      date: Date(timeIntervalSinceReferenceDate: 0),
      measurement: GrowthMeasurement(weight: weight, length: length))
  }

  @Test func growthTitlesUseDisplayUnitsAndSpeakThemInFull() {
    let entry = growth(
      Weight(value: 4.2, unit: .kilograms), Length(value: 9.5, unit: .inches))
    func title(_ units: GrowthUnits, spoken: Bool) -> String {
      entry.logTitle(in: .milliliters, growthUnits: units, spoken: spoken)
    }
    #expect(
      title(.metric, spoken: false)
        == "Weight \(4.2.formatted()) kg, Length \(24.13.formatted()) cm")
    #expect(
      title(.metric, spoken: true)
        == "Weight \(4.2.formatted()) kilograms, Length \(24.13.formatted()) centimeters")
    #expect(
      title(.imperial, spoken: false)
        == "Weight 9 lb \(4.2.formatted()) oz, Length \(9.5.formatted()) in")
    #expect(
      title(.imperial, spoken: true)
        == "Weight 9 pounds \(4.2.formatted()) ounces, Length \(9.5.formatted()) inches")
  }

  @Test(arguments: [
    (9.0, 15.96, "10 lb 0.0 oz", "10 pounds 0 ounces"),
    (9, 15.94, "9 lb 15.9 oz", "9 pounds 15.9 ounces"),
    (1, 1, "1 lb 1.0 oz", "1 pound 1 ounce"),
    (0, 12.5, "0 lb 12.5 oz", "0 pounds 12.5 ounces"),
  ])
  func poundsAndOuncesRoundOnce(
    pounds: Double, ounces: Double, shown: String, spoken: String
  ) {
    let weight = Weight(value: pounds + ounces / 16, unit: .pounds)
    let locale = Locale(identifier: "en_US")
    #expect(GrowthUnits.imperial.text(weight, locale: locale) == shown)
    #expect(GrowthUnits.imperial.text(weight, spoken: true, locale: locale) == spoken)
  }

  @Test func failedMeasurementEditUsesTheChosenUnits() {
    let edit = CareEvent(
      kind: .correction(
        entryID: UUID(), replacement: growth(Weight(value: 4200, unit: .grams))))
    func title(_ units: GrowthUnits) -> String? {
      edit.failedCorrectionTitle(in: .milliliters, growthUnits: units, projected: nil)
    }
    #expect(title(.metric) == "Edit: Weight \(4.2.formatted()) kilograms")
    #expect(title(.imperial) == "Edit: Weight 9 pounds \(4.2.formatted()) ounces")
  }
}
