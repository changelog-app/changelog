import Foundation
import Testing

@testable import Core

@MainActor
struct TimelineAmountTests {
  /// After the entries every practice log starts with.
  private static let end = Date(timeIntervalSince1970: 1_767_700_800)

  nonisolated private static func ml(_ value: Double) -> Volume {
    Volume(value: value, unit: .milliliters)
  }

  nonisolated private static func oz(_ value: Double) -> Volume {
    Volume(value: value, unit: .fluidOunces)
  }

  private static func bottle(_ amount: Volume?) -> CareEvent {
    CareEvent(date: end - 3000, kind: .bottle(amount: amount, milk: .breastMilk))
  }

  private static func pump(_ amount: Volume?) -> CareEvent {
    CareEvent(date: end - 2000, kind: .pump(amount: amount, duration: 900))
  }

  private func withStore(
    _ events: [CareEvent], _ test: @MainActor (QuickLogStore, URL) async throws -> Void
  ) async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      for event in events { try await env.journal.append(event) }
      let store = QuickLogStore(
        source: .local(env.journal), widgetPublisher: .discarding,
        undoClock: QuickLogUndoTests.ManualClock().clock())
      await store.refresh()
      try await test(store, url)
    }
  }

  struct StepCase: Sendable {
    let original: Volume
    let steps: Int
    let expected: Volume
    let limit: AmountStep.Limit?

    init(_ original: Volume, _ steps: Int, _ expected: Volume, _ limit: AmountStep.Limit? = nil) {
      (self.original, self.steps) = (original, steps)
      (self.expected, self.limit) = (expected, limit)
    }
  }

  @Test(arguments: [
    StepCase(ml(95), -1, ml(85)), StepCase(ml(95), 1, ml(105)), StepCase(ml(95), 0, ml(95)),
    StepCase(ml(95), -9, ml(5), .minimum), StepCase(ml(95), -40, ml(5), .minimum),
    StepCase(ml(10), -1, ml(10), .minimum), StepCase(ml(495), -1, ml(485)),
    StepCase(ml(495), 1, ml(500), .maximum), StepCase(ml(495), 3, ml(500), .maximum),
    StepCase(ml(500), 1, ml(500), .maximum), StepCase(ml(600), 1, ml(600), .maximum),
    StepCase(ml(600), -1, ml(500), .maximum), StepCase(ml(600), -2, ml(490)),
    StepCase(oz(3.2), -1, oz(2.7)), StepCase(oz(3.2), 1, oz(3.7)),
    StepCase(oz(3.2), -20, oz(0.2), .minimum), StepCase(oz(15.8), 1, oz(16), .maximum),
    StepCase(oz(15.8), -1, oz(15.3)), StepCase(oz(1.0000001), -2, oz(0.5000001), .minimum),
  ])
  func stepsCountFromTheEntry(_ test: StepCase) {
    let step = AmountStep.from(test.original, in: test.original.unit, steps: test.steps)
    #expect(step == AmountStep(volume: test.expected, limit: test.limit))
  }

  @Test func distanceAloneDecidesTheStep() {
    #expect([0, 23, 24, 47, 48, -23, -24, -48].map(AmountStep.count) == [0, 0, 1, 1, 2, 0, -1, -2])
    let slide = [23.0, 24, 72, 24, 23].map {
      AmountStep.from(Self.ml(495), in: .milliliters, steps: AmountStep.count(for: $0)).volume
    }
    #expect(slide == [495, 500, 500, 500, 495].map(Self.ml))
  }

  @Test func stepsUseTheUnitOfSettingsAndKeepTheOriginalAtZero() {
    let original = Self.ml(120)
    #expect(AmountStep.from(original, in: .fluidOunces, steps: 0).volume == original)
    let more = AmountStep.from(original, in: .fluidOunces, steps: 1).volume
    #expect(more.unit == .fluidOunces)
    #expect(abs(more.value - (original.value(in: .fluidOunces) + 0.5)) < 1e-8)
    let locale = Locale(identifier: "en_US")
    #expect(
      AmountStep.change(from: original, to: more, in: .fluidOunces, locale: locale) == "+0.5 fl oz")
    #expect(
      AmountStep.change(from: original, to: Self.ml(110), in: .milliliters, locale: locale)
        == "−10 mL")
  }

  @Test func onlyFinishedEntriesWithAnAmountChange() async throws {
    let nursing = CareEvent(date: Self.end - 5000, kind: .nursingStart(side: .left))
    let growth = GrowthMeasurement(weight: Weight(value: 4.2, unit: .kilograms))
    let bottle = Self.bottle(Self.ml(120))
    let pump = Self.pump(Self.ml(95))
    let events = [
      nursing, CareEvent(date: Self.end - 4000, kind: .nursingStop(startID: nursing.id)),
      bottle, CareEvent(date: Self.end - 2900, kind: .bottle(amount: nil)), pump,
      CareEvent(date: Self.end - 1000, kind: .pump(amount: nil, duration: 300)),
      CareEvent(date: Self.end - 900, kind: .diaper(.wet)),
      CareEvent(date: Self.end - 800, kind: .growth(growth)),
      CareEvent(date: Self.end - 700, kind: .note("Nap")),
      CareEvent(date: Self.end - 600, kind: .nursingStart(side: .left)),
    ]
    try await withStore(events) { store, url in
      #expect(store.entries.count == events.count - 1)
      let changeable = store.entries.filter(store.canChangeAmount)
      #expect(Set(changeable.map(\.id)) == [bottle.id, pump.id])
      for entry in store.entries where !changeable.contains(entry) {
        #expect(store.amountStep(1, of: entry, in: .milliliters) == nil)
        #expect(await !store.changeAmount(of: entry, to: Self.ml(50)))
      }

      try Data("invalid\n".utf8).write(to: url)
      await store.refresh()
      #expect(!changeable.contains(where: store.canChangeAmount))
    }
  }

  @Test func onlyTheAmountChanges() async throws {
    try await withStore([Self.bottle(Self.ml(120)), Self.pump(Self.ml(95))]) { store, _ in
      for entry in store.entries {
        #expect(await store.changeAmount(of: entry, to: Self.ml(130)))
      }
      let values = Set(store.entries.map { "\($0.value)" })
      #expect(
        values == [
          "\(Entry.bottle(date: Self.end - 3000, amount: Self.ml(130), milk: .breastMilk))",
          "\(Entry.pump(end: Self.end - 2000, amount: Self.ml(130), duration: 900))",
        ])
    }
  }

  @Test func theStartingAmountWritesNothing() async throws {
    try await withStore([Self.bottle(Self.ml(120))]) { store, url in
      let entry = try #require(store.entries.first)
      let bytes = try Data(contentsOf: url)
      let start = AmountStep.from(Self.ml(120), in: .fluidOunces, steps: 0).volume
      #expect(await !store.changeAmount(of: entry, to: start))
      #expect(try Data(contentsOf: url) == bytes)
      #expect(store.undoEntry == nil && store.savedCount == 0)
    }
  }

  @Test func undoBringsAnAmountAboveTheMaximumBackExactly() async throws {
    try await withStore([Self.bottle(Self.ml(600))]) { store, _ in
      let entry = try #require(store.entries.first)
      #expect(store.amountStep(1, of: entry, in: .fluidOunces) == nil)
      let less = try #require(store.amountStep(-1, of: entry, in: .fluidOunces))
      #expect(less == Self.oz(16))
      #expect(await store.changeAmount(of: entry, to: less))
      #expect(await store.undo())
      #expect(store.entries == [entry])
    }
  }
}

extension TimelineAmountTests {
  @Test func slideAndUndoMatchTheSheetOnBothPhones() async throws {
    let events = [Self.bottle(Self.ml(120)), Self.pump(Self.ml(95))]
    @MainActor func results(slides: Bool) async throws -> [Outcome] {
      var results: [Outcome] = []
      try await CareShortcutsTests.withEnvironment { _, url in
        let directory = url.deletingLastPathComponent()
        let hub = InMemorySyncHub()
        let store = QuickLogStore(
          source: .practice(
            try SyncSession.practice(
              directory: directory.appending(path: "a"),
              transport: hub.endpoint(phone: SyncSession.youID))),
          widgetPublisher: .discarding)
        let partner = QuickLogStore(
          session: try SyncSession.practice(
            directory: directory.appending(path: "b"),
            transport: hub.endpoint(phone: SyncSession.partnerID),
            caregiverID: SyncSession.partnerID))
        await store.refresh()
        await partner.refresh()
        for event in events { try #require(await store.save(event)) }
        let own = store.entries.filter { entry in events.contains { $0.id == entry.id } }
        @MainActor func record() async throws {
          await store.syncTask?.value
          await partner.retrySync()
          #expect(partner.entries == store.entries)
          results.append(try Outcome(store, now: Self.end))
        }
        try await record()
        for entry in own {
          let changed = entry.value.replacingAmount(Self.ml(130))
          let saved =
            slides
            ? await store.changeAmount(of: entry, to: Self.ml(130))
            : await store.correct(entry.id, replacement: changed, expecting: entry.value)
          #expect(saved)
          try await record()
          let restored =
            slides
            ? await store.undo()
            : await store.correct(entry.id, replacement: entry.value, expecting: changed)
          #expect(restored)
          try await record()
        }
      }
      return results
    }
    let slid = try await results(slides: true)
    #expect(try await slid == results(slides: false))
    #expect(slid.map { $0 == slid[0] } == [true, false, true, false, true])
    #expect(slid.contains { $0.widget != slid[0].widget })
  }

  private struct Outcome: Equatable {
    let entries: [TimelineEntry]
    let totals: [String]
    let widget: WidgetSnapshot
    let estimate: FeedEstimate

    @MainActor
    init(_ store: QuickLogStore, now: Date) throws {
      let summary = try #require(store.summary)
      entries = store.entries
      totals = TimelineDays.group(entries, now: now, calendar: .current)
        .map { $0.summary(runningIDs: []) }
      let preference = EstimatePreference.automatic(fallbackMinutes: 180)
      widget = WidgetSnapshot(
        summary: summary, generatedAt: now, preference: preference, calendar: .current)
      estimate = summary.nextFeedEstimate(preference: preference, now: now, calendar: .current)
    }
  }

  @Test(arguments: [true, false])
  func anotherPhonesEditBlocksUndo(isShown: Bool) async throws {
    try await CareShortcutsTests.withEnvironment { env, _ in
      let bottle = Self.bottle(Self.ml(120))
      try await env.journal.append(bottle)
      let store = QuickLogStore(source: .local(env.journal), widgetPublisher: .discarding)
      await store.refresh()
      let entry = try #require(store.entries.first)
      #expect(await store.changeAmount(of: entry, to: Self.ml(130)))
      let offer = try #require(store.activeUndo)
      let theirs = entry.value.replacingAmount(Self.ml(80))
      let seen = Timeline.observedIDs(for: entry.id, in: try await env.journal.load())
      try await env.journal.append(
        CareEvent(
          kind: .correction(entryID: entry.id, replacement: theirs, observed: Array(seen))))
      if isShown {
        await store.refresh()
        #expect(store.undoEntry == nil)
      }
      #expect(await !store.undo(offerID: offer.id))
      await store.refresh()
      #expect(store.entries.map(\.value) == [theirs])
    }
  }

  @Test func anEntryOfAnOldBuildCanBeUndoneBesideARunningPump() async throws {
    try await withStore([]) { store, url in
      let lines = """
        {"date":25.0004,"id":"\(UUID())","kind":{"bottle":{"amount":{"value":120,"unit":"milliliters"}}}}
        {"date":26.5,"id":"\(UUID())","kind":{"pumpStart":{}}}

        """
      try Data(lines.utf8).write(to: url)
      await store.refresh()
      let changeable = store.entries.filter(store.canChangeAmount)
      #expect(store.entries.count == 2 && changeable.count == 1)
      let entry = try #require(changeable.first)
      #expect(await store.changeAmount(of: entry, to: Self.ml(130)))
      #expect(await store.undo())
      #expect(store.entries.contains { $0.value.recordedAmount == Self.ml(120) })
    }
  }

  @Test func aSecondSlideReplacesTheOffer() async throws {
    try await withStore([Self.bottle(Self.ml(120))]) { store, _ in
      let first = try #require(store.entries.first)
      #expect(await store.changeAmount(of: first, to: Self.ml(130)))
      let old = try #require(store.activeUndo)
      let second = try #require(store.entries.first)
      #expect(await store.changeAmount(of: second, to: Self.ml(140)))
      #expect(await !store.undo(offerID: old.id))
      #expect(await store.undo())
      #expect(store.entries == [second])
      #expect(store.undoEntry == nil)
    }
  }

  @Test func aLaterSaveOrRemovalEndsTheOffer() async throws {
    try await withStore([Self.bottle(Self.ml(120))]) { store, _ in
      let entry = try #require(store.entries.first)
      #expect(await store.changeAmount(of: entry, to: Self.ml(130)))
      #expect(await store.save(.diaper(.wet)))
      #expect(store.undoEntry == nil)
      let current = try #require(store.entries.first { $0.id == entry.id })
      #expect(await store.changeAmount(of: current, to: Self.ml(140)))
      let changed = try #require(store.entries.first { $0.id == entry.id })
      #expect(await store.correct(entry.id, replacement: nil, expecting: changed.value))
      #expect(store.activeUndo?.edited == nil)
      #expect(await store.undo())
      #expect(store.entries.contains(changed))
    }
  }

  @Test func aFailedSaveKeepsTheAmountAndItsRetryOffersUndo() async throws {
    try await withStore([Self.bottle(Self.ml(120))]) { store, url in
      let entry = try #require(store.entries.first)
      let bytes = try Data(contentsOf: url)
      try Data("invalid\n".utf8).write(to: url)
      let more = try #require(store.amountStep(1, of: entry, in: .milliliters))
      #expect(await !store.changeAmount(of: entry, to: more))
      #expect(store.undoEntry == nil && store.savedCount == 0)
      let failure = try #require(store.failures.first)
      try bytes.write(to: url)
      await store.refresh()
      #expect(store.entries == [entry])
      #expect(await store.retry(failure.id))
      #expect(store.entries.first?.value.recordedAmount == more)
      #expect(store.undoEntry == entry)
      #expect(await store.undo())
      #expect(store.entries == [entry])
    }
  }

  @Test func accessibilityActionsStepBothWaysUntilALimit() async throws {
    try await withStore([Self.bottle(Self.ml(485)), Self.pump(Self.ml(15))]) { store, _ in
      @MainActor func act(_ id: UUID, _ steps: Int) async throws -> String? {
        let entry = try #require(store.entries.first { $0.id == id })
        guard let amount = store.amountStep(steps, of: entry, in: .milliliters) else { return nil }
        let count = store.savedCount
        #expect(await store.changeAmount(of: entry, to: amount))
        #expect(store.savedCount == count + 1)
        guard case .saved(let event) = store.banner else { return nil }
        return event.amountAnnouncement
      }
      let bottle = try #require(store.entries.first { $0.value.amountKind == "Bottle" }).id
      let pump = try #require(store.entries.first { $0.value.amountKind == "Pump" }).id
      #expect(try await act(bottle, 1) == "Changes saved. Bottle, 495 milliliters.")
      #expect(try await act(bottle, 1) == "Changes saved. Bottle, 500 milliliters. Maximum.")
      #expect(try await act(bottle, 1) == nil)
      #expect(try await act(pump, -1) == "Changes saved. Pump, 5 milliliters. Minimum.")
      #expect(try await act(pump, -1) == nil)
      #expect(try await act(pump, 1) == "Changes saved. Pump, 15 milliliters.")
    }
  }
}
