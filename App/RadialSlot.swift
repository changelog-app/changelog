import Core
import Foundation

enum RadialSlot {
  case bottle, diaper, nursing, pump
  case stopNursing(UUID)

  var isStop: Bool {
    if case .stopNursing = self { return true }
    return false
  }

  var offersAmounts: Bool {
    switch self {
    case .bottle, .pump: true
    default: false
    }
  }

  var name: String {
    switch self {
    case .bottle: "Bottle"
    case .diaper: "Diaper"
    case .nursing: "Nursing"
    case .pump: "Pump"
    case .stopNursing: "Stop nursing"
    }
  }

  struct Choice {
    let id: String
    let label: String
    let title: String
    let action: String
    let kind: CareEvent.Kind
    var minutes = 0
    /// Minutes from a pump's start to its end, which is what the ring's time says.
    var countBack = 0
    var lastUsed = false
    var limit: String?

    /// How long ago: the outer ring's time, else the choice's own, which only Stop has.
    func minutes(outer: Int?) -> Int { outer ?? minutes }

    func event(at now: Date, minutes override: Int? = nil) -> CareEvent {
      CareEvent(
        date: now.addingTimeInterval(-60 * Double((override ?? minutes) + countBack)), kind: kind)
    }
  }

  @MainActor func choices(
    store: QuickLogStore, unit: VolumeUnit, times: [Int], bottleAmounts: String = ""
  ) -> [Choice] {
    switch self {
    case .diaper:
      DiaperKind.allCases.map { (kind: DiaperKind) -> Choice in
        let label = kind.rawValue.capitalized
        return Choice(
          id: "diaper.\(kind.rawValue)", label: label, title: "\(label) diaper",
          action: "Log \(kind.rawValue) diaper", kind: .diaper(kind))
      }
    case .nursing:
      [Side.left, .both, .right].map { (side: Side) -> Choice in
        let label = side.rawValue.capitalized
        return Choice(
          id: "nursing.\(side.rawValue)", label: label,
          title: side == .both ? "Both sides" : "\(label) side",
          action: side == .both ? "Start both sides" : "Start \(side.rawValue) side",
          kind: .nursingStart(side: side))
      }
    case .bottle:
      bottleChoices(unit, stored: bottleAmounts, store: store)
    case .pump:
      amountChoices(
        unit, last: store.summary?.lastPumpAmount,
        countBack: store.summary?.pumpCountBack ?? Summary.defaultPumpLength,
        title: { "Pump, \($0)" },
        kind: { .pump(amount: $0, duration: nil) })
    case .stopNursing(let id):
      stops(.nursingStop(startID: id), times: times)
    }
  }

  @MainActor private func bottleChoices(
    _ unit: VolumeUnit, stored: String, store: QuickLogStore
  ) -> [Choice] {
    let last: Volume? =
      if case .bottle(let amount, _) = store.summary?.lastBottle?.kind { amount } else { nil }
    let milk = store.lastMilkType
    let suffix = milk.map { ", \($0.displayName.lowercased())" } ?? ""
    return amountChoices(
      unit, last: last, stored: stored, title: { $0 + suffix },
      kind: { .bottle(amount: $0, milk: milk) })
  }

  private func amountChoices(
    _ unit: VolumeUnit, last: Volume?, stored: String = "", countBack: Int = 0,
    title: (String) -> String, kind: (Volume?) -> CareEvent.Kind
  ) -> [Choice] {
    let ring = BottleAmountRing(
      last: last, unit: unit, maximum: SheetVolume.maximum(for: unit), stored: stored)
    return ring.values.enumerated().map { index, value in
      guard let value else {
        let less = index == 0
        let label = less ? "Less" : "More"
        let bound = (less ? ring.minimum : ring.maximum).formatted()
        return Choice(
          id: "\(name.lowercased()).\(label)", label: label, title: label, action: "",
          kind: kind(nil),
          limit: "\(less ? "Minimum" : "Maximum") is \(bound) \(unit.displayName)")
      }
      let volume = Volume(value: value, unit: unit)
      let label = volume.formattedValue(in: unit)
      let spokenUnit =
        unit == .milliliters
        ? (value == 1 ? "milliliter" : "milliliters")
        : (value == 1 ? "fluid ounce" : "fluid ounces")
      let spoken = title("\(label) \(spokenUnit)").lowercased()
      return Choice(
        id: "\(name.lowercased()).\(index)", label: label,
        title: title("\(label) \(unit.displayName)"),
        action: "Log \(spoken)", kind: kind(volume), countBack: countBack,
        lastUsed: ring.lastUsed == value)
    }
  }

  private func stops(_ kind: CareEvent.Kind, times: [Int]) -> [Choice] {
    times.map { minutes in
      Choice(
        id: "time.\(minutes)", label: DurationText.compact(minutes: minutes), title: name,
        action: "Stop, ended \(DurationText.spoken(minutes: minutes)) ago", kind: kind,
        minutes: minutes)
    }
  }

  struct AccessibleChoice {
    let title: String
    let choice: Choice
    let minutes: Int

    @MainActor func save(to store: QuickLogStore, now: Date, practice: RadialPractice? = nil) {
      choice.commit(minutes: minutes, now: now, to: store, practice: practice)
    }
  }

  @MainActor func accessibleChoices(
    _ choices: [Choice], store: QuickLogStore, times: [Int], now: Date
  ) -> [AccessibleChoice] {
    choices.filter { $0.limit == nil }.flatMap { (choice: Choice) -> [AccessibleChoice] in
      let offsets = isStop ? [choice.minutes] : [0] + times
      return offsets.compactMap { (minutes: Int) -> AccessibleChoice? in
        guard store.radialRejection(for: choice.event(at: now, minutes: minutes), now: now) == nil
        else { return nil }
        let ago =
          "\(choice.countBack > 0 ? "ended " : "")\(DurationText.spoken(minutes: minutes)) ago"
        let title = isStop || minutes == 0 ? choice.action : "\(choice.action), \(ago)"
        return AccessibleChoice(title: title, choice: choice, minutes: minutes)
      }
    }
  }
}

/// The introduction's ring: its own unit, amounts and times, and nothing is saved.
struct RadialPractice {
  let unit: VolumeUnit
  let times: [Int]
  var touched: @MainActor () -> Void = {}
  var released: @MainActor () -> Void = {}
  let chose: @MainActor (CareEvent) -> Void

  var amounts: String { unit == .milliliters ? "90,120,150" : "3,4,5" }
}

extension RadialSlot.Choice {
  @MainActor func commit(
    minutes: Int, now: Date, to store: QuickLogStore, practice: RadialPractice?
  ) {
    let event = event(at: now, minutes: minutes)
    guard store.radialRejection(for: event, now: now) == nil else { return }
    if let practice { return practice.chose(event) }
    AppReports.shared.tapped(.saveFromRing)
    Task { _ = await store.save(event, radialMinutes: minutes) }
  }
}
