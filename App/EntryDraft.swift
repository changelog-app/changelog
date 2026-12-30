import Core
import Foundation

struct EntryDraft {
  enum NursingSideChoice: Hashable {
    case recorded
    case side(Side?)
  }

  enum Kind: String {
    case bottle = "Bottle"
    case nursing = "Nursing"
    case pump = "Pump"
    case diaper = "Diaper"
    case note = "Note"

    static let careKinds: [Kind] = [.bottle, .nursing, .pump, .diaper]
  }

  var kind: Kind {
    didSet { amount.keepsRecorded = kind == amountKind }
  }
  var date: Date
  var amount = AmountDraft(
    unit: UserDefaults.standard.string(forKey: "bottleVolumeUnit")
      .flatMap(VolumeUnit.init(rawValue:)) ?? .milliliters)
  private var amountKind: Kind?
  var milk: MilkType?
  var diaper: DiaperKind = .wet
  var side: Side?
  private var nursingChoice: NursingSideChoice = .recorded
  private var original: TimelineEntry?
  var hasEnd = true
  var hasDuration = false
  private var originalDuration: TimeInterval?
  var end: Date
  var note = ""

  init(_ value: Entry) {
    date = value.date
    end = date
    switch value {
    case .bottle(_, let volume, let milk):
      kind = .bottle
      self.milk = milk
      setAmount(volume)
    case .diaper(_, let kind):
      self.kind = .diaper
      diaper = kind
    case .nursing(_, let end, let side):
      kind = .nursing
      self.side = side
      hasEnd = end != nil
      self.end = end ?? Date()
    case .growth: kind = .note  // Never shown: a measurement opens GrowthEntrySheet.
    case .note(_, let text):
      kind = .note
      note = text
    case .pumping(let start):
      kind = .pump
      date = start
      end = start
      hasDuration = false
    case .pump(let end, let amount, let duration):
      kind = .pump
      self.end = end
      date = end.addingTimeInterval(-(duration ?? 0))
      hasDuration = duration != nil
      originalDuration = duration
      setAmount(amount)
    }
  }

  init(_ entry: TimelineEntry) {
    self.init(entry.value)
    original = entry
  }

  var keepsRecordedSide: Bool {
    guard case .nursing(_, _, let stored) = original?.value else { return false }
    return original?.nursingSplit != nil || original?.shownNursingSide != stored
  }

  var replacesNursingSplit: Bool {
    kind == .nursing && keepsRecordedSide && nursingChoice != .recorded
  }

  var nursingSelection: NursingSideChoice {
    get { keepsRecordedSide ? nursingChoice : .side(side) }
    set {
      nursingChoice = newValue
      switch newValue {
      case .recorded:
        if case .nursing(_, _, let stored) = original?.value { side = stored }
      case .side(let selected):
        side = selected
      }
    }
  }

  func canSave(ready: Bool, validation: String?) -> Bool {
    ready && validation == nil && (replacesNursingSplit || replacement != original?.value)
  }

  private mutating func setAmount(_ volume: Volume?) {
    if let volume {
      amount = AmountDraft(recorded: volume)
      amountKind = kind
    }
  }

  var showsAmount: Bool { kind == .bottle || kind == .pump }

  private var duration: TimeInterval? {
    guard hasDuration else { return nil }
    if let originalDuration, end.addingTimeInterval(-originalDuration) == date {
      return originalDuration
    }
    return end.timeIntervalSince(date)
  }

  var replacement: Entry {
    switch kind {
    case .bottle:
      .bottle(date: date, amount: amount.validation.volume, milk: milk)
    case .diaper: .diaper(date: date, kind: diaper)
    case .nursing: .nursing(start: date, end: hasEnd ? end : nil, side: side)
    case .note: .note(date: date, text: NoteText.normalized(note) ?? "")
    case .pump: .pump(end: end, amount: amount.validation.volume, duration: duration)
    }
  }
}
