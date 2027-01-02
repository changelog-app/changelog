import Core
import Foundation
import Observation

/// An entry open for editing, field by field. What nobody touches is saved as it was, also its seconds.
struct EntryDraft {
  enum Kind: String { case bottle, diaper, nursing, pump, growth, note }

  enum NursingSideChoice: Hashable {
    case recorded
    case side(Side?)
  }

  /// The control a reason belongs to. The amount and a typed measurement show their own.
  enum Place { case amount, measurement, growth, note, start, running, end, time }

  struct Issue: Equatable {
    let place: Place
    let reason: String
  }

  let kind: Kind
  let original: TimelineEntry
  private var opening: Entry?
  /// When it was, or when a feed or a pump started.
  var date: Date
  /// When a feed ended. A pump's recorded end.
  var end: Date
  private(set) var isRunning = false
  private var hasEnd = false
  /// A pump's duration.
  var minutes: Int?
  private var recordedDuration: TimeInterval?
  var amount = AmountDraft(
    unit: UserDefaults.standard.string(forKey: "bottleVolumeUnit")
      .flatMap(VolumeUnit.init(rawValue:)) ?? .milliliters)
  var milk: MilkType?
  var diaper: DiaperKind = .wet
  private var side: Side?
  private(set) var nursingChoice: NursingSideChoice = .recorded
  var growth = GrowthDraft()
  var note = ""

  init(_ entry: TimelineEntry, growthUnits: GrowthUnits = .metric) {
    original = entry
    date = entry.value.date
    end = date
    switch entry.value {
    case .bottle(_, let volume, let milk):
      kind = .bottle
      self.milk = milk
      if let volume { amount = AmountDraft(recorded: volume) }
    case .diaper(_, let kind):
      self.kind = .diaper
      diaper = kind
    case .nursing(_, let end, let side):
      kind = .nursing
      self.side = side
      isRunning = end == nil
      hasEnd = end != nil
      self.end = end ?? date
    case .growth(_, let measurement):
      kind = .growth
      growth = GrowthDraft(measurement, units: growthUnits)
    case .note(_, let text):
      kind = .note
      note = text
    case .pumping: kind = .pump
    case .pump(let end, let volume, let duration):
      kind = .pump
      self.end = end
      recordedDuration = duration
      minutes = recordedMinutes
      if let volume { amount = AmountDraft(recorded: volume) }
    }
    opening = replacement
  }

  var replacement: Entry {
    switch kind {
    case .bottle: .bottle(date: date, amount: amount.validation.volume, milk: milk)
    case .diaper: .diaper(date: date, kind: diaper)
    case .nursing: .nursing(start: date, end: isRunning ? nil : end, side: side)
    case .pump: .pump(end: pumpEnd, amount: amount.validation.volume, duration: duration)
    case .growth: .growth(date: date, measurement: growth.measurement)
    case .note: .note(date: date, text: NoteText.normalized(note) ?? "")
    }
  }

  var isChanged: Bool { replacesNursingSplit || replacement != opening }

  // MARK: Pump

  private var recordedMinutes: Int? { recordedDuration.map { max(1, Int($0 / 60)) } }

  private var duration: TimeInterval? {
    minutes == recordedMinutes ? recordedDuration : minutes.map { TimeInterval($0 * 60) }
  }

  /// Exactly the recorded end until someone changes the start or the length.
  private var pumpEnd: Date {
    date == original.value.date && minutes == recordedMinutes
      ? end : date.addingTimeInterval(duration ?? 0)
  }

  /// Set if the draft's pump has a length.
  var pumpLength: TimeInterval? { kind == .pump ? duration : nil }

  // MARK: Nursing

  /// The first choice of an end is now. One that was there comes back.
  mutating func setRunning(_ running: Bool, now: Date) {
    isRunning = running
    guard !running, !hasEnd else { return }
    end = now
    hasEnd = true
  }

  /// The timer knows more than the saved side: a change of sides, or the side nursed on.
  var keepsRecordedSide: Bool {
    guard case .nursing(_, _, let stored) = original.value else { return false }
    return original.nursingSplit != nil || original.shownNursingSide != stored
  }

  var replacesNursingSplit: Bool { keepsRecordedSide && nursingChoice != .recorded }

  var shownSide: Side? {
    keepsRecordedSide && nursingChoice == .recorded ? original.shownNursingSide : side
  }

  /// The chosen side again means no side. The recorded one always brings back what was recorded.
  mutating func tapSide(_ tapped: Side) {
    let recorded = keepsRecordedSide && tapped == original.shownNursingSide
    if recorded, nursingChoice != .recorded {
      chooseSide(.recorded)
    } else {
      chooseSide(.side(shownSide == tapped ? nil : tapped))
    }
  }

  mutating func chooseSide(_ choice: NursingSideChoice) {
    nursingChoice = choice
    switch choice {
    case .recorded:
      if case .nursing(_, _, let stored) = original.value { side = stored }
    case .side(let selected): side = selected
    }
  }

  /// What the change makes of the feed's sides. Nil: nothing was replaced.
  var splitNotice: String? {
    guard !isRunning, original.nursingSplit != nil, replacesNursingSplit else { return nil }
    return side == .both
      ? "The split will be removed. Both sides stay."
      : "The split will be replaced with one side."
  }

  /// With the times in the draft. Nil while the feed runs or its split is replaced.
  var shownSplit: NursingSplit? {
    guard !isRunning, !replacesNursingSplit, let split = original.nursingSplit else { return nil }
    return split.adjusting(start: date, end: end) ?? split
  }

  // MARK: Reasons

  /// What is wrong with the values by themselves.
  var issue: Issue? {
    switch kind {
    case .bottle, .pump:
      return amount.validation.hint.map { Issue(place: .amount, reason: $0) }
    case .growth:
      let typed = TrendsGrowthField.allCases.lazy.compactMap {
        growth[$0].message(locale: .current)
      }
      if let reason = typed.first { return Issue(place: .measurement, reason: reason) }
      if growth.measurement == GrowthMeasurement() {
        return Issue(place: .growth, reason: "Enter at least one measurement.")
      }
      guard case .growth(_, let recorded) = original.value,
        !growth.canSave(replacing: recorded)
      else { return nil }
      return Issue(place: .growth, reason: "Measurement is out of range.")
    case .note: return Self.noteIssue(note).map { Issue(place: .note, reason: $0) }
    case .diaper, .nursing: return nil
    }
  }

  static func noteIssue(_ text: String) -> String? {
    guard NoteText.normalized(text) == nil else { return nil }
    return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? "Write a note." : "Keep your note to \(NoteText.maxLength) characters."
  }

  /// The control to correct for what the journal would refuse.
  func place(of error: CorrectionError, now: Date) -> Place {
    guard kind == .nursing else { return .time }
    switch error {
    case .endBeforeStart, .nursingSplitEnd: return .end
    case .inFuture: return !isRunning && date <= now ? .end : .start
    case .overlapsNursing where isRunning: return .running
    case .overlapsNursing: return date == original.value.date ? .end : .start
    default: return .start
    }
  }
}

/// The new note nobody added yet. In memory only: gone once it is added, this iPhone is erased or the app quits.
@MainActor
@Observable
final class NoteDraft {
  var text = ""
  @ObservationIgnored private var eraseGeneration: UUID?

  func forget(unless generation: UUID) {
    if eraseGeneration != generation { text = "" }
    eraseGeneration = generation
  }

  var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  /// False: it is neither saved nor kept for a retry, so the text stays here.
  func add(to store: QuickLogStore, at date: Date) async -> Bool {
    guard let note = NoteText.normalized(text) else { return false }
    let event = CareEvent(date: date, kind: .note(note))
    let saved = await store.save(event)
    guard saved || store.failures.contains(where: { $0.id == event.id }) else { return false }
    text = ""
    return true
  }
}
