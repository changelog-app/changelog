import Core
import SwiftUI
import UIKit

@MainActor final class StopAccessibilityFocus {
  private var focused: Set<UUID> = []

  func post(for id: UUID, button: UIButton) {
    guard focused.insert(id).inserted else { return }
    UIAccessibility.post(notification: .layoutChanged, argument: button)
  }
}

extension EnvironmentValues {
  @Entry var stopAccessibilityFocus: StopAccessibilityFocus?
  @Entry var ownsStopFocus = false
}

struct RadialSlotControl: View {
  let slot: RadialSlot
  let store: QuickLogStore
  let face: SlotFace
  let label: String
  let id: String
  let primary: () -> Void
  var hint: String?
  var focusStop: UUID?
  @Environment(\.radialInteraction) private var radial
  @Environment(\.stopAccessibilityFocus) private var stopAccessibilityFocus
  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.isEnabled) private var enabled
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.listClearance) private var clearance
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @State private var pressed = false
  var shortcuts = ShortcutSettings()

  var body: some View {
    let ready = enabled && store.phase == .ready
    let canHold = ready && radial != nil && !voiceOver && !switchControl
    Group {
      if face.stop {
        face.modifier(PebblePressSurface(stop: true, pressed: pressed))
      } else {
        face.overlay {
          if contrast == .increased {
            Capsule().strokeBorder(palette.estimateOutline(for: contrast), lineWidth: 1.5)
          }
        }
        .modifier(PebblePressSurface(drawsSurface: false, pressed: pressed))
      }
    }
    .hiddenBehindRing()
    .accessibilityHidden(true)
    .overlay {
      RadialMenuControl(
        primary: primary, label: label, id: id, hint: hint, enabled: enabled, canHold: canHold,
        actions: radial != nil && ready ? actions : { [] }, store: store, pressed: $pressed,
        focus: focusRequest(ready: ready),
        clearance: clearance, animatesReveal: !reduceMotion, practice: radial?.practice,
        update: { state, origin, point, frame in
          let times = ringTimes
          let anchor = RadialInteraction.Anchor(
            slot: slot, face: face, frame: frame, accessibility: typeSize.isAccessibilitySize,
            times: times)
          let liveChoices = state == .began ? ringChoices(times) : []
          radial?.update(
            state, anchor: anchor, choices: liveChoices, location: (origin, point), store: store)
        })
    }
    .onChange(of: canHold) { _, current in
      if !current { radial?.cancel() }
    }
  }

  private func actions() -> [RadialSlot.AccessibleChoice] {
    let times = ringTimes
    return slot.accessibleChoices(
      ringChoices(times), store: store, times: times, now: RadialSlot.now)
  }

  private var ringTimes: [Int] {
    radial?.practice?.times ?? shortcuts.value.ringMinutes(stopping: slot.isStop)
  }

  private func ringChoices(_ times: [Int]) -> [RadialSlot.Choice] {
    let practice = radial?.practice
    return slot.choices(
      store: store, unit: practice?.unit ?? unit, times: times,
      bottleAmounts: practice?.amounts ?? shortcuts.bottleAmounts(in: unit))
  }

  private func focusRequest(ready: Bool) -> ((UIButton) -> Void)? {
    guard ready, voiceOver || switchControl, let focusStop, let stopAccessibilityFocus else {
      return nil
    }
    return { stopAccessibilityFocus.post(for: focusStop, button: $0) }
  }
}

private struct RadialMenuControl: UIViewRepresentable {
  let primary: () -> Void
  let label: String
  let id: String
  let hint: String?
  let enabled: Bool
  let canHold: Bool
  let actions: () -> [RadialSlot.AccessibleChoice]
  let store: QuickLogStore
  @Binding var pressed: Bool
  var focus: ((UIButton) -> Void)?
  let clearance: ListClearance?
  let animatesReveal: Bool
  let practice: RadialPractice?
  var update: (UIGestureRecognizer.State, CGPoint, CGPoint, CGRect) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> Button {
    let button = Button(type: .system)
    button.isAccessibilityElement = true
    let coordinator = context.coordinator
    button.addAction(UIAction { _ in coordinator.activate() }, for: .primaryActionTriggered)
    let hold = coordinator.hold
    hold.minimumPressDuration = 0.35
    hold.allowableMovement = 10
    hold.cancelsTouchesInView = true
    hold.delaysTouchesBegan = true
    hold.delegate = coordinator
    hold.addTarget(coordinator, action: #selector(Coordinator.held))
    button.addGestureRecognizer(hold)
    return button
  }

  func updateUIView(_ button: Button, context: Context) {
    context.coordinator.update = update
    context.coordinator.canHold = canHold
    context.coordinator.hold.touched = practice?.touched
    context.coordinator.hold.released = practice?.released
    button.clearance = clearance
    button.animatesReveal = animatesReveal
    context.coordinator.primary = primary
    button.highlightChanged = { pressed = $0 }
    if button.isEnabled != enabled { button.isEnabled = enabled }
    button.accessibilityLabel = label
    button.accessibilityHint = hint
    button.accessibilityIdentifier = id
    button.customActions = customActions
    button.focus = focus
    button.scheduleFocus()
  }

  private func customActions() -> [UIAccessibilityCustomAction] {
    actions().map { option in
      UIAccessibilityCustomAction(name: option.title) { (_: UIAccessibilityCustomAction) -> Bool in
        option.save(to: store, now: RadialSlot.now, practice: practice)
        return true
      }
    }
  }

  final class Button: UIButton {
    var highlightChanged: ((Bool) -> Void)?
    var focus: ((UIButton) -> Void)?
    var clearance: ListClearance?
    var animatesReveal = true
    var customActions: () -> [UIAccessibilityCustomAction] = { [] }

    /// Built when asked for: with the minutes other times become possible, and nothing draws the button again.
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
      get { customActions() }
      set {}
    }

    /// Partly behind a bar or the footer.
    var isCovered: Bool {
      clearance.map { !$0.isClear(convert(bounds, to: nil)) } ?? false
    }

    func reveal() {
      var view = superview
      while let current = view, !(current is UIScrollView) { view = current.superview }
      guard let clearance, let list = view as? UIScrollView else { return }
      var offset = list.contentOffset
      offset.y += clearance.distance(to: convert(bounds, to: nil))
      list.setContentOffset(offset, animated: animatesReveal)
    }

    override var isHighlighted: Bool {
      didSet {
        guard oldValue != isHighlighted else { return }
        Task { @MainActor [weak self] in
          guard let self else { return }
          highlightChanged?(isHighlighted)
        }
      }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      scheduleFocus()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      scheduleFocus()
    }

    func scheduleFocus() {
      guard window != nil, !bounds.isEmpty, focus != nil else { return }
      Task { @MainActor [weak self] in
        // A feed starts from its drawer: focus lands only once the drawer is gone.
        while self?.window?.rootViewController?.presentedViewController != nil {
          try? await Task.sleep(for: .milliseconds(100))
        }
        guard let self, window != nil, !bounds.isEmpty, isEnabled else { return }
        var view: UIView? = self
        while let ancestor = view {
          guard !ancestor.isHidden else { return }
          view = ancestor.superview
        }
        focus?(self)
      }
    }
  }
  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    let hold = RadialHoldRecognizer(target: nil, action: nil)
    var canHold = false
    var update: ((UIGestureRecognizer.State, CGPoint, CGPoint, CGRect) -> Void)?
    var primary: (() -> Void)?

    func activate() {
      // UIKit can deliver the primary action after the hold's release callback.
      guard !hold.recognizedCurrentTouch else { return }
      if let button = hold.view as? Button, button.isCovered { return button.reveal() }
      primary?()
    }

    @objc func held() {
      guard let button = hold.view as? UIButton else { return }
      let frame = button.convert(button.bounds, to: nil)
      let opening: [UIGestureRecognizer.State] = [.began, .changed, .ended]
      if !hold.recognizedCurrentTouch, opening.contains(hold.state) {
        // A hold judged from late, batched touches can change state twice in one delivery.
        hold.recognizedCurrentTouch = true
        update?(.began, hold.origin, hold.origin, frame)
        if hold.state == .began { return }
      }
      update?(hold.state, hold.origin, hold.current, frame)
      if hold.state == .cancelled, hold.lateTap {
        // The hold timer ran while a tap's release was held back: perform the tap.
        hold.recognizedCurrentTouch = false
        button.performPrimaryAction()
      }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      canHold && (hold.view as? Button)?.isCovered != true
    }
  }
}
