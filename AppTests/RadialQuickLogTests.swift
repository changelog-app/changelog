import Foundation
import Testing

@testable import Core

@MainActor
struct RadialQuickLogTests {
  @Test func stopTimeLabelsUseCompactDurations() {
    let journal = Journal(url: URL(fileURLWithPath: "unused-radial-labels-\(UUID()).jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    let slot = RadialSlot.stopNursing(UUID())
    let minutes = Array(TimeShortcutPreferences.allowedMinutes)
    let choices = slot.choices(store: store, unit: .milliliters, times: minutes)
    #expect(choices.map(\.label) == minutes.map { DurationText.compact(minutes: $0) })
  }

  /// Stop's inner ring is the time. Every other button takes it from the outer ring.
  @Test func eachRingChoiceSavesItsOwnTime() throws {
    let journal = Journal(url: URL(fileURLWithPath: "unused-radial-times-\(UUID()).jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func ago(_ slot: RadialSlot, choice index: Int, outer: Int?) -> TimeInterval {
      let choice = slot.choices(store: store, unit: .milliliters, times: [5, 10, 15])[index]
      return now.timeIntervalSince(
        choice.event(at: now, minutes: choice.minutes(outer: outer)).date)
    }
    #expect(ago(.stopNursing(UUID()), choice: 1, outer: nil) == 600)
    #expect(ago(.bottle, choice: 1, outer: 15) == 900)
    #expect(ago(.bottle, choice: 1, outer: nil) == 0)
  }

  @Test(arguments: [VolumeUnit.milliliters, .fluidOunces])
  func practiceHandsOverTheChoiceAndSavesNothing(_ unit: VolumeUnit) async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).jsonl")
    let store = QuickLogStore(journal: Journal(url: url), publisher: .discarding)
    store.phase = .ready
    var chosen: [CareEvent] = []
    let practice = RadialPractice(unit: unit, times: [5, 15, 30]) { chosen.append($0) }
    let choices = RadialSlot.bottle.choices(
      store: store, unit: unit, times: practice.times, bottleAmounts: practice.amounts)
    #expect(
      choices.map(\.label) == (unit == .milliliters ? ["90", "120", "150"] : ["3", "4", "5"]))
    choices[1].commit(minutes: 5, now: .now, to: store, practice: practice)
    #expect(chosen.count == 1)
    #expect(store.entries.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }

  @Test func bottleShortcutOverridesRestorePerUnitWithTimeRingOff() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = ShortcutSettings(defaults: defaults)
    settings.setBottleAmounts([90, 130, 170], in: .milliliters)
    settings.setBottleAmounts([5, 2.5, 4], in: .fluidOunces)
    let reloaded = ShortcutSettings(defaults: defaults)
    reloaded.ringEnabled = false
    #expect(reloaded.bottleAmounts(in: .milliliters) == "90.0,130.0,170.0")
    #expect(reloaded.bottleAmounts(in: .fluidOunces) == "2.5,4.0,5.0")
    reloaded.setBottleAmounts([], in: .fluidOunces)
    #expect(reloaded.bottleAmounts(in: .fluidOunces).isEmpty)
    #expect(!reloaded.bottleAmounts(in: .milliliters).isEmpty)
  }

  @Test func bottleChoicesUseLatestCareTimeAndExcludeDisabledActions() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = QuickLogStore(
      journal: Journal(url: directory.appending(path: "events.jsonl")), publisher: .discarding)
    await store.refresh()
    let now = Date.now - 60
    let slot = RadialSlot.bottle
    func choices() -> [RadialSlot.Choice] {
      slot.choices(store: store, unit: .fluidOunces, times: [15])
    }

    #expect(choices().map(\.label) == ["2.5", "3", "3.5"])
    let full = Volume(value: 16, unit: .fluidOunces)
    let older = Volume(value: 4, unit: .fluidOunces)
    try #require(
      await store.save(CareEvent(date: now, kind: .bottle(amount: full, milk: .formula))))
    try #require(await store.save(CareEvent(date: now - 900, kind: .bottle(amount: older))))
    let capped = choices()
    #expect(capped.map(\.label) == ["15.5", "16", "More"])
    #expect(capped.map(\.lastUsed) == [false, true, false])
    #expect(capped.last?.limit == "Maximum is 16 fl oz")
    let actions = slot.accessibleChoices(capped, store: store, times: [15], now: now + 60)
    #expect(actions.count == 4)
    #expect(actions.map(\.title).contains("Log 15.5 fluid ounces, formula, 15 minutes ago"))

    try #require(await store.save(CareEvent(date: now + 30, kind: .bottle(amount: nil))))
    #expect(choices().map(\.label) == ["2.5", "3", "3.5"])
    #expect(choices().allSatisfy { !$0.lastUsed })
  }

  @Test(arguments: [
    (VolumeUnit.milliliters, ["60", "90", "120"], 90.0),
    (VolumeUnit.fluidOunces, ["2.5", "3", "3.5"], 3.0),
  ])
  func pumpChoicesOwnTheirAmounts(unit: VolumeUnit, labels: [String], last: Double) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = QuickLogStore(
      journal: Journal(url: directory.appending(path: "events.jsonl")), publisher: .discarding)
    await store.refresh()
    func choices() -> [RadialSlot.Choice] {
      RadialSlot.pump.choices(store: store, unit: unit, times: [15])
    }

    #expect(choices().map(\.label) == labels)
    #expect(choices().allSatisfy { !$0.lastUsed })
    let amount = Volume(value: last, unit: unit)
    try #require(
      await store.save(CareEvent(date: .now - 60, kind: .pump(amount: amount, duration: nil))))
    #expect(choices().map(\.lastUsed) == [false, true, false])
    #expect(choices()[1].kind == .pump(amount: amount, duration: nil))
    #expect(choices()[1].title == "Pump, \(labels[1]) \(unit.displayName)")
    #expect(choices()[1].action.hasPrefix("Log pump, \(labels[1]) "))

    let most = Volume(value: Double(SheetVolume.maximum(for: unit)), unit: unit)
    try #require(
      await store.save(CareEvent(date: .now - 30, kind: .pump(amount: most, duration: nil))))
    #expect(choices().map(\.lastUsed) == [false, true, false])
    #expect(choices().last?.label == "More" && choices().last?.limit != nil)
  }

  /// The ring's time is when a pump was over. The start is counted back, and no length is made up.
  @Test(arguments: [nil, 20])
  func pumpRingCountsBackToTheStart(known: Int?) async throws {
    let now = Date.now
    let earlier = known.map {
      CareEvent(date: now - 36_000, kind: .pump(amount: nil, duration: Double($0 * 60)))
    }
    try await EntryEditSessionTests.withStore([earlier].compactMap(\.self)) { store, journal, _ in
      let choices = RadialSlot.pump.choices(store: store, unit: .milliliters, times: [15])
      let back = Double(known ?? 15) * 60
      for (minutes, title) in [
        (0, choices[1].action), (15, "\(choices[1].action), ended 15 minutes ago"),
      ] {
        let event = choices[1].event(at: now, minutes: minutes)
        #expect(abs(now.timeIntervalSince(event.date) - Double(minutes * 60) - back) < 0.01)
        #expect(event.kind == choices[1].kind)
        let actions = RadialSlot.pump.accessibleChoices(
          choices, store: store, times: [15], now: now)
        #expect(actions.contains { $0.title == title })
      }
      let event = choices[1].event(at: now, minutes: 15)
      try #require(await store.save(event, radialMinutes: 15))
      let started = (now - 900 - back).formatted(date: .omitted, time: .shortened)
      #expect(store.receipt?.detail(entry: nil) == "Started \(started)")
      #expect(store.receipt?.minutes == 15 + (known ?? 15))
      let saved = try #require(try await journal.load().last)
      #expect(saved.kind == .pump(amount: Volume(value: 90, unit: .milliliters), duration: nil))
      #expect(store.summary?.lastPumpLength == known)
    }
  }

  @Test func pumpRingNamesThePumpItOverlapsByItsStart() async throws {
    let now = Date.now
    let last = CareEvent(date: now - 300, kind: .pump(amount: nil, duration: 1200))
    try await EntryEditSessionTests.withStore([last]) { store, _, _ in
      let choices = RadialSlot.pump.choices(store: store, unit: .milliliters, times: [])
      let start = (now - 1500).formatted(date: .omitted, time: .shortened)
      #expect(
        store.radialRejection(for: choices[1].event(at: now), now: now)
          == "Overlaps the \(start) pump session")
      #expect(
        RadialSlot.pump.accessibleChoices(choices, store: store, times: [], now: now).isEmpty)
    }
  }

  @Test func undoBackdatedNursingStartThenStartAndStopWithTap() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()

    let start = CareEvent(date: Date.now - 30 * 60, kind: .nursingStart(side: .both))
    try #require(await store.save(start, radialMinutes: 30))
    #expect(store.radialMinutes(for: start.id) == 30)
    #expect(store.receipt?.minutes == 30)
    let open = try #require(store.entries.first)
    try #require(await store.correct(open.id, replacement: nil, expecting: open.value))
    #expect(store.summary?.openNursing == nil)
    #expect(store.entries.isEmpty)
    try #require(await store.save(.nursingStart(side: nil)))
    let tapStart = try #require(store.summary?.openNursing)
    #expect(store.radialMinutes(for: tapStart.id) == nil)
    #expect(store.receipt?.event.id == tapStart.id)
    #expect(await store.save(.nursingStop(startID: tapStart.id)))
  }
}
