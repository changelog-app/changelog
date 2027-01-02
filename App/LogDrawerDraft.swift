import Core
import Foundation
import Observation

/// What is typed and chosen in an open log drawer. Whoever opens the drawer holds it: iOS can build the drawer's
/// content again when the app returns, and view state starts over then. In memory only, one for each opening.
@MainActor
@Observable
final class LogDrawerDraft: Identifiable {
  enum Kind: String, CaseIterable {
    case bottle, diaper, nursing, pump, growth, note
  }

  let kind: Kind
  var amount: AmountDraft
  var milk: MilkType?
  var diaper = DiaperKind.preselected
  /// Nursing: a feed that is over, not a timer.
  var past = false
  var side: Side?
  var minutes: Int?
  /// When it was, or when a feed started.
  var time = LogTimeSelection.now
  /// When a feed ended.
  var endTime = LogTimeSelection.now
  /// Pump: the start someone set. Nil: counted back, by the length or else by `countBack`.
  private var chosenStart: LogTimeSelection?
  private var countBack = Summary.defaultPumpLength
  var growth: GrowthDraft
  /// Growth and note: also an earlier date.
  var day = GrowthTime.now
  /// The last entry's values are in.
  private(set) var isFilled = false
  @ObservationIgnored private let eraseGeneration: UUID

  init(_ kind: Kind, in store: QuickLogStore) {
    self.kind = kind
    amount = AmountDraft(unit: SettingsPreferences().volumeUnit)
    side = store.summary?.nextNursingSide
    minutes = kind == .nursing ? 10 : nil
    growth = Self.newGrowth(in: store)
    eraseGeneration = store.eraseGeneration
  }

  /// A widget or Siri can ask for the drawer that is already open: it goes on. Any other opening starts fresh.
  static func opening(
    _ kind: Kind, over open: LogDrawerDraft?, in store: QuickLogStore
  ) -> LogDrawerDraft {
    if let open, open.kind == kind, open.eraseGeneration == store.eraseGeneration { return open }
    return Report.timed(.prepareDrawer) { LogDrawerDraft(kind, in: store) }
  }

  /// Once, as soon as the entries are there. The controls are disabled until then.
  func fill(from store: QuickLogStore, unit: VolumeUnit) {
    guard !isFilled, store.phase == .ready else { return }
    isFilled = true
    switch kind {
    case .bottle:
      var last: Volume?
      if case .bottle(let amount, _) = store.summary?.lastBottle?.kind { last = amount }
      amount = AmountDraft(last: last, unit: unit)
      milk = store.lastMilkType
    case .pump:
      amount = AmountDraft(last: store.summary?.lastPumpAmount, unit: unit)
      countBack = store.summary?.pumpCountBack ?? countBack
    case .growth:
      if growth.measurement == GrowthMeasurement(), !growth.hasInvalidField {
        growth = Self.newGrowth(in: store)
      }
    case .diaper, .nursing, .note: break
    }
  }

  // MARK: Pump

  /// A start nobody set moves with the length, so that the pump ends now.
  var start: LogTimeSelection {
    get { chosenStart ?? .offset(LogTimeOffset(minutes: minutes ?? countBack)) }
    set { chosenStart = newValue }
  }

  /// A pump is stored by its end. Without a length it has only its start.
  func pump(startingAt start: Date) -> CareEvent {
    CareEvent(
      date: start.addingTimeInterval(length ?? 0),
      kind: .pump(amount: amount.validation.volume, duration: length))
  }

  func pumpIssue(
    _ start: Date, _ now: Date, _ through: Date? = nil, in store: QuickLogStore
  ) -> String? {
    // Not the event's date: rounded to milliseconds, a pump that ends now can end after now.
    store.logSessionIssue(
      for: .pump(
        end: start.addingTimeInterval(length ?? 0), amount: amount.validation.volume,
        duration: length),
      through: through?.addingTimeInterval(length ?? 0), now: now
    )?.logSheetMessage(pumpLength: length)
  }

  private var length: TimeInterval? { minutes.map { TimeInterval($0 * 60) } }

  private static func newGrowth(in store: QuickLogStore) -> GrowthDraft {
    GrowthDraft(
      lastReadings: GrowthDraft.lastReadings(in: store.entries),
      units: SettingsPreferences().growthUnits)
  }
}
