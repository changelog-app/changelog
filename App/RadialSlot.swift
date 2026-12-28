import Core
import Foundation

enum RadialSlot {
  case bottle, diaper, nursing, pump
  case stopNursing(UUID)
  case stopPump(UUID)

  var isStop: Bool {
    switch self {
    case .stopNursing, .stopPump: true
    default: false
    }
  }

  var isBottle: Bool {
    if case .bottle = self { return true }
    return false
  }

  var name: String {
    switch self {
    case .bottle: "Bottle"
    case .diaper: "Diaper"
    case .nursing: "Nursing"
    case .pump: "Pump"
    case .stopNursing: "Stop nursing"
    case .stopPump: "Stop pumping"
    }
  }

  struct Choice {
    let id: String
    let label: String
    let title: String
    let action: String
    let kind: CareEvent.Kind
    var minutes = 0
    var lastUsed = false
    var limit: String?

    func event(at now: Date, minutes override: Int? = nil) -> CareEvent {
      CareEvent(date: now.addingTimeInterval(-60 * Double(override ?? minutes)), kind: kind)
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
      (unit == .milliliters ? [60, 90, 120] : [2, 3, 4]).map { (value: Int) -> Choice in
        let volume = Volume(value: Double(value), unit: unit)
        let spoken = "\(value) \(unit == .milliliters ? "milliliters" : "fluid ounces")"
        return Choice(
          id: "pump.\(value)", label: "\(value)", title: "Pump, \(value) \(unit.displayName)",
          action: "Log pump, \(spoken)", kind: .pump(amount: volume, duration: nil),
          lastUsed: store.summary?.lastPumpAmount?.value(in: unit) == volume.value)
      }
    case .stopNursing(let id):
      stops(.nursingStop(startID: id), times: times)
    case .stopPump(let id):
      stops(.pumpStop(startID: id), times: times)
    }
  }

  @MainActor private func bottleChoices(
    _ unit: VolumeUnit, stored: String, store: QuickLogStore
  ) -> [Choice] {
    let last: Volume? =
      if case .bottle(let amount, _) = store.summary?.lastBottle?.kind { amount } else { nil }
    let milk = store.lastMilkType
    let ring = BottleAmountRing(
      last: last, unit: unit, maximum: SheetVolume.maximum(for: unit),
      stored: stored)
    return ring.values.enumerated().map { index, value in
      guard let value else {
        let less = index == 0
        let label = less ? "Less" : "More"
        let bound = (less ? ring.minimum : ring.maximum).formatted()
        return Choice(
          id: "bottle.\(label)", label: label, title: label, action: "",
          kind: .bottle(amount: nil, milk: milk),
          limit: "\(less ? "Minimum" : "Maximum") is \(bound) \(unit.displayName)")
      }
      let volume = Volume(value: value, unit: unit)
      let label = volume.formattedValue(in: unit)
      let suffix = milk.map { ", \($0.displayName.lowercased())" } ?? ""
      let spokenUnit =
        unit == .milliliters
        ? (value == 1 ? "milliliter" : "milliliters")
        : (value == 1 ? "fluid ounce" : "fluid ounces")
      return Choice(
        id: "bottle.\(index)", label: label, title: "\(label) \(unit.displayName)\(suffix)",
        action: "Log \(label) \(spokenUnit)\(suffix)", kind: .bottle(amount: volume, milk: milk),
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

    @MainActor func save(to store: QuickLogStore, now: Date) {
      let event = choice.event(at: now, minutes: minutes)
      guard store.radialRejection(for: event, now: now) == nil else { return }
      Task { _ = await store.save(event, radialMinutes: minutes) }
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
        let title =
          isStop || minutes == 0
          ? choice.action : "\(choice.action), \(DurationText.spoken(minutes: minutes)) ago"
        return AccessibleChoice(title: title, choice: choice, minutes: minutes)
      }
    }
  }
}
