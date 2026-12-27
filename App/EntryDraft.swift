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
    case measurement = "Measurement"
    case note = "Note"

    static let careKinds: [Kind] = [.bottle, .nursing, .pump, .diaper]
  }

  var kind: Kind
  var date: Date
  var amount = ""
  private struct OriginalAmount {
    let volume: Volume
    let text: String
    let kind: Kind
  }
  private var originalAmount: OriginalAmount?
  var unit =
    UserDefaults.standard.string(forKey: "bottleVolumeUnit")
    .flatMap(VolumeUnit.init(rawValue:)) ?? .milliliters
  var milk: MilkType?
  var diaper: DiaperKind = .wet
  var side: Side?
  private var nursingChoice: NursingSideChoice = .recorded
  private var original: TimelineEntry?
  var hasEnd = true
  var hasDuration = false
  private var originalDuration: TimeInterval?
  var end: Date
  var growth = GrowthDraft()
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
    case .growth(_, let measurement):
      kind = .measurement
      growth = GrowthDraft(measurement)
    case .note(_, let text):
      kind = .note
      note = text
    case .pumping(let start):
      kind = .pump
      date = start
      end = Date()
      hasEnd = false
      hasDuration = true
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
      amount = volume.value.formatted(
        .number.grouping(.never).precision(.significantDigits(1...17)))
      unit = volume.unit
      originalAmount = OriginalAmount(volume: volume, text: amount, kind: kind)
    }
  }

  var showsAmount: Bool { kind == .bottle || (kind == .pump && hasEnd) }

  private var duration: TimeInterval? {
    guard hasDuration else { return nil }
    if let originalDuration, end.addingTimeInterval(-originalDuration) == date {
      return originalDuration
    }
    return end.timeIntervalSince(date)
  }

  var amountValidation: SheetVolume.Validation {
    guard let originalAmount, originalAmount.volume.value.isFinite, originalAmount.volume.value > 0,
      originalAmount.kind == kind, originalAmount.volume.unit == unit,
      originalAmount.text == amount
    else {
      return SheetVolume.parse(amount, unit: unit, locale: .current)
    }
    return .valid(originalAmount.volume)
  }

  var replacement: Entry {
    switch kind {
    case .bottle:
      .bottle(date: date, amount: amountValidation.volume, milk: milk)
    case .diaper: .diaper(date: date, kind: diaper)
    case .nursing: .nursing(start: date, end: hasEnd ? end : nil, side: side)
    case .measurement: .growth(date: date, measurement: growth.measurement)
    case .note: .note(date: date, text: NoteText.normalized(note) ?? "")
    case .pump:
      if hasEnd {
        .pump(end: end, amount: amountValidation.volume, duration: duration)
      } else {
        .pumping(start: date)
      }
    }
  }
}
