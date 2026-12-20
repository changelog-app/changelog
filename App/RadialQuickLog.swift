import Core
import SwiftUI
import UIKit
// swiftlint:disable:next duplicate_imports
import UIKit.UIGestureRecognizerSubclass

enum RadialSlot {
  case bottle, diaper, nursing, pump
  case stopNursing(UUID)
  case stopPump(UUID)

  static let times = [5, 15, 30]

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

  @MainActor func choices(store: QuickLogStore, unit: VolumeUnit) -> [Choice] {
    switch self {
    case .diaper:
      DiaperKind.allCases.map { kind in
        let label = kind.rawValue.capitalized
        return Choice(
          id: "diaper.\(kind.rawValue)", label: label, title: "\(label) diaper",
          action: "Log \(kind.rawValue) diaper", kind: .diaper(kind))
      }
    case .nursing:
      [Side.left, .both, .right].map { side in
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
      stops(.nursingStop(startID: id))
    case .stopPump(let id):
      stops(.pumpStop(startID: id))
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
    return AmountControl.presets(in: unit, kind: bottle ? .bottle : .pump).map { value in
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

  private func stops(_ kind: CareEvent.Kind) -> [Choice] {
    Self.times.map { minutes in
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
  }

  struct Presentation {
    let slot: RadialSlot
    let choices: [RadialSlot.Choice]
    let layout: RadialLayout
    let face: SlotFace
    let faceFrame: CGRect
    let primaryRejections: [String?]
    let timeRejections: [[String?]]
    var hit = RadialLayout.Hit()

    var choice: RadialSlot.Choice? { hit.primary.map { choices[$0] } }
    var minutes: Int { hit.secondary.map { RadialSlot.times[$0] } ?? choice?.minutes ?? 0 }
    var rejection: String? {
      guard let primary = hit.primary else { return nil }
      if let reason = primaryRejections[primary] { return reason }
      if let secondary = hit.secondary { return timeRejections[primary][secondary] }
      return nil
    }

    var selection: String? {
      if hit.hub { return "hub" }
      guard rejection == nil, let choice else { return nil }
      return hit.secondary.map { "\(choice.id).\(RadialSlot.times[$0])" } ?? choice.id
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

  func place(in frame: CGRect) {
    if self.frame != frame { cancel() }
    self.frame = frame
  }

  func begin(
    _ anchor: Anchor, choices: [RadialSlot.Choice], origin: CGPoint, store: QuickLogStore
  ) {
    let slot = anchor.slot
    guard presentation == nil, store.phase == .ready,
      let layout = RadialLayout(
        origin: origin, safeFrame: frame.insetBy(dx: 8, dy: 0), count: choices.count,
        accessibility: anchor.accessibility, stop: slot.isStop)
    else { return }
    let now = RadialSlot.now
    presentation = Presentation(
      slot: slot, choices: choices, layout: layout, face: anchor.face, faceFrame: anchor.frame,
      primaryRejections: choices.map { store.radialRejection(for: $0.event(at: now), now: now) },
      timeRejections: slot.isStop
        ? []
        : choices.map { choice in
          RadialSlot.times.map { minutes in
            store.radialRejection(for: choice.event(at: now, minutes: minutes), now: now)
          }
        })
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
    Task { _ = await store.saveRadial(event, minutes: result.minutes) }
  }

  func cancel() { presentation = nil }
}

extension EnvironmentValues {
  @Entry var radialInteraction: RadialInteraction?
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

struct RadialTrigger: ViewModifier {
  let slot: RadialSlot
  let store: QuickLogStore
  let face: SlotFace
  @Environment(\.radialInteraction) private var interaction
  @Environment(\.isEnabled) private var enabled
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @State private var frame = CGRect.zero
  @State private var earlier = false

  func body(content: Content) -> some View {
    if let interaction {
      let choices = slot.choices(store: store, unit: unit)
      let canHold = enabled && store.phase == .ready && !voiceOver && !switchControl
      let anchor = RadialInteraction.Anchor(
        slot: slot, face: face, frame: frame, accessibility: typeSize.isAccessibilitySize)
      content
        .onGeometryChange(for: CGRect.self) {
          $0.frame(in: .global)
        } action: {
          frame = $0
        }
        .gesture(
          RadialHold(enabled: canHold) { state, origin, point in
            guard canHold else { return }
            switch state {
            case .began:
              interaction.begin(anchor, choices: choices, origin: origin, store: store)
            case .changed: interaction.move(to: point)
            case .ended: interaction.end(at: point, store: store)
            case .cancelled, .failed: interaction.cancel()
            default: break
            }
          }
        )
        .onChange(of: canHold) { _, current in
          if !current { interaction.cancel() }
        }
        .accessibilityActions {
          if enabled && store.phase == .ready {
            ForEach(choices, id: \.id) { choice in
              let now = RadialSlot.now
              if store.radialRejection(for: choice.event(at: now), now: now) == nil {
                Button(choice.action) {
                  let event = choice.event(at: RadialSlot.now)
                  Task { _ = await store.saveRadial(event, minutes: choice.minutes) }
                }
              }
            }
            if !slot.isStop { Button("Earlier…") { earlier = true } }
          }
        }
        .sheet(isPresented: $earlier) { RadialEarlier(slot: slot, choices: choices, store: store) }
    } else {
      content
    }
  }
}

private struct RadialHold: UIGestureRecognizerRepresentable {
  let enabled: Bool
  let update: @MainActor (UIGestureRecognizer.State, CGPoint, CGPoint) -> Void

  final class Recognizer: UILongPressGestureRecognizer {
    private(set) var origin = CGPoint.zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
      if state == .possible, let touch = touches.first { origin = touch.location(in: nil) }
      super.touchesBegan(touches, with: event)
    }
  }

  func makeUIGestureRecognizer(context: Context) -> Recognizer {
    let recognizer = Recognizer(target: nil, action: nil)
    recognizer.minimumPressDuration = 0.35
    recognizer.allowableMovement = 10
    recognizer.isEnabled = enabled
    return recognizer
  }

  func updateUIGestureRecognizer(_ recognizer: Recognizer, context: Context) {
    recognizer.isEnabled = enabled
  }

  func handleUIGestureRecognizerAction(_ recognizer: Recognizer, context: Context) {
    update(recognizer.state, recognizer.origin, context.converter.location(in: .global))
  }
}

struct RadialEarlier: View {
  let slot: RadialSlot
  let choices: [RadialSlot.Choice]
  let store: QuickLogStore
  @State private var index = 0
  @State private var minutes = 5
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let choice = choices[index]
    let now = RadialSlot.now
    let reason = store.radialRejection(for: choice.event(at: now, minutes: minutes), now: now)
    NavigationStack {
      Form {
        Picker(slot.name, selection: $index) {
          ForEach(choices.indices, id: \.self) { index in Text(choices[index].title).tag(index) }
        }
        RadialTimeStepper(minutes: $minutes, now: now)
        if let reason { Text(reason) }
      }
      .navigationTitle("Earlier")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Log") {
            let event = choice.event(at: RadialSlot.now, minutes: minutes)
            Task {
              if await store.saveRadial(event, minutes: minutes) { dismiss() }
            }
          }

          struct RadialTimeStepper: View {
            @Binding var minutes: Int
            let now: Date

            var body: some View {
              let time = now.addingTimeInterval(-60 * Double(minutes))
                .formatted(date: .omitted, time: .shortened)
              let spoken = minutes == 0 ? "Now" : "\(minutes) minutes ago"
              Stepper(value: $minutes, in: 0...1440, step: 5) {
                VStack(alignment: .leading) {
                  Text("When")
                  Text(minutes == 0 ? "Now, \(time)" : "\(minutes) min ago, \(time)")
                    .foregroundStyle(.secondary)
                }
              }
              .accessibilityLabel("When")
              .accessibilityValue("\(spoken), \(time)")
              .accessibilityIdentifier("whenStepper")
            }
          }
          .disabled(reason != nil || store.phase != .ready)
        }
      }
    }
  }
}
