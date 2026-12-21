import Core
import SwiftUI
import UIKit
// swiftlint:disable:next duplicate_imports
import UIKit.UIGestureRecognizerSubclass

enum RadialSlot {
  case bottle, diaper, nursing, pump
  case stopNursing(UUID)
  case stopPump(UUID)

  @MainActor static var now: Date {
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.enabled && UserDefaults.standard.bool(forKey: "qaRadialClock") {
        return QAHooks.date(.now)
      }
    #endif
    return .now
  }

  var isStop: Bool {
    switch self {
    case .stopNursing, .stopPump: true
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

    func event(at now: Date, minutes override: Int? = nil) -> CareEvent {
      CareEvent(date: now.addingTimeInterval(-60 * Double(override ?? minutes)), kind: kind)
    }
  }

  @MainActor func choices(store: QuickLogStore, unit: VolumeUnit, times: [Int]) -> [Choice] {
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
      amounts(unit, bottle: true, store: store)
    case .pump:
      amounts(unit, bottle: false, store: store)
    case .stopNursing(let id):
      stops(.nursingStop(startID: id), times: times)
    case .stopPump(let id):
      stops(.pumpStop(startID: id), times: times)
    }
  }

  @MainActor private func amounts(
    _ unit: VolumeUnit, bottle: Bool, store: QuickLogStore
  ) -> [Choice] {
    let last: Volume? =
      if !bottle {
        store.summary?.lastPumpAmount
      } else if case .bottle(let amount, _) = store.summary?.lastBottle?.kind { amount } else {
        nil
      }
    let milk = bottle ? store.lastMilkType : nil
    let presets = AmountControl.presets(in: unit, kind: bottle ? .bottle : .pump)
    return presets.map { (value: Int) -> Choice in
      let volume = Volume(value: Double(value), unit: unit)
      let suffix = milk.map { " \($0.displayName.lowercased())" } ?? ""
      let amount = "\(value) \(unit.displayName)"
      let spoken = "\(value) \(unit == .milliliters ? "milliliters" : "fluid ounces")"
      return Choice(
        id: "\(bottle ? "bottle" : "pump").\(value)", label: "\(value)",
        title: bottle ? amount + suffix : "Pump, \(amount)",
        action: bottle ? "Log \(spoken)\(suffix)" : "Log pump, \(spoken)",
        kind: bottle ? .bottle(amount: volume, milk: milk) : .pump(amount: volume, duration: nil),
        lastUsed: last?.value(in: unit) == volume.value)
    }
  }

  private func stops(_ kind: CareEvent.Kind, times: [Int]) -> [Choice] {
    times.map { minutes in
      Choice(
        id: "time.\(minutes)", label: "\(minutes)m", title: name,
        action: "Stop, ended \(minutes) minutes ago", kind: kind, minutes: minutes)
    }
  }
}

@Observable @MainActor
final class RadialInteraction {
  struct Anchor {
    let slot: RadialSlot
    let face: SlotFace
    let frame: CGRect
    let accessibility: Bool
    let times: [Int]
  }

  struct Presentation {
    let slot: RadialSlot
    let choices: [RadialSlot.Choice]
    let layout: RadialLayout
    let face: SlotFace
    let faceFrame: CGRect
    let primaryRejections: [String?]
    let timeRejections: [[String?]]
    let times: [Int]
    var hit = RadialLayout.Hit()

    var choice: RadialSlot.Choice? { hit.primary.map { choices[$0] } }
    var minutes: Int { hit.secondary.map { times[$0] } ?? choice?.minutes ?? 0 }
    var rejection: String? {
      guard let primary = hit.primary else { return nil }
      if let reason = primaryRejections[primary] { return reason }
      if let secondary = hit.secondary { return timeRejections[primary][secondary] }
      return nil
    }

    var selection: String? {
      if hit.hub { return "hub" }
      guard rejection == nil, let choice else { return nil }
      return hit.secondary.map { "\(choice.id).\(times[$0])" } ?? choice.id
    }

    var timeText: String {
      let time = minutes == 0 ? "now" : "\(minutes) min ago"
      return switch slot {
      case .nursing: "started \(time)"
      case .pump, .stopNursing, .stopPump: "ended \(time)"
      default: time
      }
    }
  }

  private var frame = CGRect.zero
  private(set) var presentation: Presentation?
  private(set) var openings = 0
  private(set) var ticks = 0
  #if DEBUG && targetEnvironment(simulator)
    private(set) var qaPreview: Presentation?
    private let previews = QAHooks.enabled && UserDefaults.standard.bool(forKey: "qaRadialPreview")
  #endif

  func place(in frame: CGRect) {
    if self.frame != frame { cancel() }
    self.frame = frame
  }

  func update(
    _ state: UIGestureRecognizer.State, anchor: Anchor, choices: [RadialSlot.Choice],
    location: (origin: CGPoint, current: CGPoint), store: QuickLogStore
  ) {
    switch state {
    case .began:
      begin(anchor, choices: choices, origin: location.origin, store: store)
      #if DEBUG && targetEnvironment(simulator)
        // XCTest returns after release. Preview keeps a render copy, not a live gesture.
        if previews { qaPreview = presentation }
      #endif
    case .changed: move(to: location.current)
    case .ended: end(at: location.current, store: store)
    case .cancelled, .failed: cancel()
    default: break
    }
  }

  func begin(
    _ anchor: Anchor, choices: [RadialSlot.Choice], origin: CGPoint, store: QuickLogStore
  ) {
    let slot = anchor.slot
    guard presentation == nil, store.phase == .ready,
      let layout = RadialLayout(
        origin: origin, safeFrame: frame.insetBy(dx: 8, dy: 0), count: choices.count,
        accessibility: anchor.accessibility, stop: slot.isStop,
        timeRingEnabled: !anchor.times.isEmpty)
    else { return }
    let now = RadialSlot.now
    presentation = Presentation(
      slot: slot, choices: choices, layout: layout, face: anchor.face, faceFrame: anchor.frame,
      primaryRejections: choices.map { store.radialRejection(for: $0.event(at: now), now: now) },
      timeRejections: slot.isStop
        ? []
        : choices.map { choice in
          anchor.times.map { minutes in
            store.radialRejection(for: choice.event(at: now, minutes: minutes), now: now)
          }
        },
      times: anchor.times)
    presentation?.hit = layout.hit(origin, previous: .init())
    openings += 1
  }

  func move(to point: CGPoint) {
    guard var next = presentation else { return }
    let previous = next.selection
    next.hit = next.layout.hit(point, previous: next.hit)
    if next.selection != previous, next.selection != nil { ticks += 1 }
    presentation = next
  }

  func end(at point: CGPoint, store: QuickLogStore) {
    move(to: point)
    let result = presentation
    cancel()
    guard let result, !result.hit.hub, result.rejection == nil, let choice = result.choice,
      store.phase == .ready
    else { return }
    let now = RadialSlot.now
    let event = choice.event(at: now, minutes: result.minutes)
    guard store.radialRejection(for: event, now: now) == nil else { return }
    Task { _ = await store.save(event, radialMinutes: result.minutes) }
  }

  func cancel() { presentation = nil }
}

extension EnvironmentValues {
  @Entry var radialInteraction: RadialInteraction?
}

final class RadialHoldRecognizer: UILongPressGestureRecognizer {
  private(set) var origin = CGPoint.zero
  var recognizedCurrentTouch = false

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    if state == .possible, let touch = touches.first {
      recognizedCurrentTouch = false
      origin = touch.location(in: nil)
    }
    super.touchesBegan(touches, with: event)
  }
}

extension View {
  @MainActor func radialHost(_ radial: RadialInteraction) -> some View {
    environment(\.radialInteraction, radial)
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: {
        radial.place(in: $0)
      }
      .onDisappear { radial.cancel() }
  }
}

extension RadialSlot {
  struct AccessibleChoice {
    let title: String
    let choice: Choice
    let minutes: Int

    @MainActor func save(to store: QuickLogStore) {
      let now = RadialSlot.now
      let event = choice.event(at: now, minutes: minutes)
      guard store.radialRejection(for: event, now: now) == nil else { return }
      Task { _ = await store.save(event, radialMinutes: minutes) }
    }
  }

  @MainActor func accessibleChoices(
    _ choices: [Choice], store: QuickLogStore, times: [Int]
  ) -> [AccessibleChoice] {
    let now = Self.now
    return choices.flatMap { (choice: Choice) -> [AccessibleChoice] in
      let offsets = isStop ? [choice.minutes] : [0] + times
      return offsets.compactMap { (minutes: Int) -> AccessibleChoice? in
        guard store.radialRejection(for: choice.event(at: now, minutes: minutes), now: now) == nil
        else { return nil }
        let title =
          isStop || minutes == 0
          ? choice.action : "\(choice.action), \(minutes) minutes ago"
        return AccessibleChoice(title: title, choice: choice, minutes: minutes)
      }
    }
  }
}
