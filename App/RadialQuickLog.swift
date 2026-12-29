import Core
import SwiftUI
import UIKit

extension RadialSlot {
  @MainActor static var now: Date {
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.enabled && UserDefaults.standard.bool(forKey: "qaRadialClock") {
        return QAHooks.date(.now)
      }
    #endif
    return .now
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
      let time = minutes == 0 ? "now" : "\(DurationText.compact(minutes: minutes)) ago"
      return switch slot {
      case .nursing: "started \(time)"
      case .pump, .stopNursing: "ended \(time)"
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

  var isOpen: Bool {
    #if DEBUG && targetEnvironment(simulator)
      presentation != nil || qaPreview != nil
    #else
      presentation != nil
    #endif
  }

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
        if previews {
          let previewsAmounts = UserDefaults.standard.bool(forKey: "qaBottleHistoryPreview")
          qaPreview = presentation
          if previewsAmounts, anchor.slot.offersAmounts {
            qaPreview?.hit = RadialLayout.Hit()
            qaPreview?.hit.primary = 1
          }
          if UserDefaults.standard.bool(forKey: "qaRadialTimePreview"), var preview = qaPreview {
            preview.hit = RadialLayout.Hit()
            preview.hit.primary = 1
            if !preview.layout.secondary.isEmpty {
              preview.hit.outer = true
              preview.hit.secondary = 1
            }
            qaPreview = preview
          }
        }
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
        origin: origin, safeFrame: frame.union(anchor.frame).insetBy(dx: 8, dy: 0),
        count: choices.count,
        accessibility: anchor.accessibility, stop: slot.isStop,
        timeRingEnabled: !anchor.times.isEmpty, centerMiddle: slot.offersAmounts)
    else { return }
    let now = RadialSlot.now
    presentation = Presentation(
      slot: slot, choices: choices, layout: layout, face: anchor.face, faceFrame: anchor.frame,
      primaryRejections: choices.map {
        $0.limit ?? store.radialRejection(for: $0.event(at: now), now: now)
      },
      timeRejections: slot.isStop
        ? []
        : choices.map { choice in
          anchor.times.map { minutes in
            if let limit = choice.limit { return limit }
            return store.radialRejection(for: choice.event(at: now, minutes: minutes), now: now)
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

private struct HiddenBehindRing: ViewModifier {
  @Environment(\.radialInteraction) private var radial

  func body(content: Content) -> some View {
    content.opacity(radial?.isOpen == true ? 0 : 1)
  }
}

extension View {
  /// A ring's numbers and words never sit on the name of a button behind it.
  func hiddenBehindRing() -> some View { modifier(HiddenBehindRing()) }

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
