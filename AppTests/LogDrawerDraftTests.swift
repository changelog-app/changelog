import Core
import Foundation
import Testing

/// iOS can build the content of an open drawer again when the app returns. The second build fills in like the first.
@MainActor
struct LogDrawerDraftTests {
  private let locale = Locale(identifier: "en_US")
  private static let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private static let log = [
    CareEvent(date: date, kind: .bottle(amount: milliliters(120), milk: .formula)),
    CareEvent(date: date + 60, kind: .pump(amount: milliliters(90), duration: nil)),
    CareEvent(
      date: date + 120,
      kind: .growth(GrowthMeasurement(weight: Weight(value: 4200, unit: .grams)))),
  ]

  private nonisolated static func milliliters(_ value: Double) -> Volume {
    Volume(value: value, unit: .milliliters)
  }

  private func withDraft(
    _ kind: LogDrawerDraft.Kind, unit: VolumeUnit = .milliliters,
    _ test: @MainActor (LogDrawerDraft, QuickLogStore) throws -> Void
  ) async throws {
    try await EntryEditSessionTests.withStore(Self.log) { store, _, _ in
      let draft = LogDrawerDraft(kind, in: store)
      draft.fill(from: store, unit: unit)
      try test(draft, store)
    }
  }

  @Test(
    arguments: [(LogDrawerDraft.Kind.bottle, "120"), (.pump, "90")], [true, false])
  func typedAmountStaysWhenTheDrawerIsBuiltAgain(
    drawer: (kind: LogDrawerDraft.Kind, last: String), typing: Bool
  ) async throws {
    try await withDraft(drawer.kind) { draft, store in
      #expect(draft.amount.text(locale: locale) == drawer.last)
      draft.amount.setText("75", locale: locale)
      if !typing { draft.amount.finishTyping() }
      draft.fill(from: store, unit: .milliliters)
      #expect(draft.amount.validation.volume == Self.milliliters(75))
      #expect(draft.amount.text(locale: locale) == "75")
    }
  }

  @Test(arguments: [LogDrawerDraft.Kind.bottle, .pump], [true, false])
  func typedOuncesStay(kind: LogDrawerDraft.Kind, typing: Bool) async throws {
    try await withDraft(kind, unit: .fluidOunces) { draft, store in
      draft.amount.setText("3.", locale: locale)
      if !typing { draft.amount.finishTyping() }
      draft.fill(from: store, unit: .fluidOunces)
      #expect(draft.amount.validation.volume == Volume(value: 3, unit: .fluidOunces))
      #expect(draft.amount.text(locale: locale) == (typing ? "3." : "3"))
    }
  }

  @Test func chosenValuesStay() async throws {
    let earlier = LogTimeSelection.offset(LogTimeOffset(minutes: 15))
    let day = GrowthTime.fixed(Self.date - 86_400)
    for kind in LogDrawerDraft.Kind.allCases {
      try await withDraft(kind) { draft, store in
        draft.milk = .breastMilk
        draft.diaper = .wet
        draft.past = true
        draft.side = .right
        draft.minutes = 25
        draft.time = earlier
        draft.endTime = earlier
        draft.start = earlier
        draft.day = day
        draft.fill(from: store, unit: .milliliters)
        #expect(draft.milk == .breastMilk)
        #expect(draft.diaper == .wet)
        #expect(draft.past)
        #expect(draft.side == .right)
        #expect(draft.minutes == 25)
        #expect(draft.time == earlier)
        #expect(draft.endTime == earlier)
        #expect(draft.start == earlier)
        #expect(draft.day == day)
      }
    }
  }

  @Test(arguments: [true, false])
  func typedGrowthStaysAlsoBeforeTheEntriesWereThere(filled: Bool) async throws {
    try await EntryEditSessionTests.withStore(Self.log) { store, _, _ in
      let draft = LogDrawerDraft(.growth, in: store)
      if filled { draft.fill(from: store, unit: .milliliters) }
      draft.growth[.weight].setText("4.5", .value, in: draft.growth.units, locale: locale)
      let typed = draft.growth.measurement
      #expect(typed.weight != nil)
      draft.fill(from: store, unit: .milliliters)
      #expect(draft.growth.measurement == typed)
    }
  }

  @Test func onlyAnotherOpeningStartsFresh() async throws {
    try await withDraft(.bottle) { draft, store in
      draft.amount.setText("75", locale: locale)
      #expect(LogDrawerDraft.opening(.bottle, over: draft, in: store) === draft)

      for open in [draft, nil] {
        let kind = open == nil ? LogDrawerDraft.Kind.bottle : .pump
        let next = LogDrawerDraft.opening(kind, over: open, in: store)
        next.fill(from: store, unit: .milliliters)
        #expect(next.amount.text(locale: locale) == (kind == .bottle ? "120" : "90"))
      }

      store.resetAfterErase()
      let erased = LogDrawerDraft.opening(.bottle, over: draft, in: store)
      erased.fill(from: store, unit: .milliliters)
      #expect(erased.amount.text(locale: locale).isEmpty)
      #expect(erased.milk == nil)
    }
  }
}
