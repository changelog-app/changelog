import SwiftUI
import UIKit
// swiftlint:disable:next duplicate_imports
import UIKit.UIGestureRecognizerSubclass

struct RadialMenuControl: UIViewRepresentable {
  let menu: UIMenu?
  let label: String
  let id: String
  let hint: String?
  let enabled: Bool
  let canHold: Bool
  let actions: [RadialSlot.AccessibleChoice]
  let store: QuickLogStore
  @Binding var pressed: Bool
  let tap: (() -> Void)?
  var update: (UIGestureRecognizer.State, CGPoint, CGPoint, CGRect) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UIButton {
    let button = UIButton(type: .system)
    button.isAccessibilityElement = true
    let coordinator = context.coordinator
    if menu == nil {
      button.addAction(UIAction { _ in coordinator.tap?() }, for: .primaryActionTriggered)
      button.addAction(
        UIAction { _ in coordinator.press?(true) }, for: [.touchDown, .touchDragEnter])
      button.addAction(
        UIAction { _ in coordinator.press?(false) },
        for: [.touchUpInside, .touchUpOutside, .touchDragExit, .touchCancel])
    }
    let hold = coordinator.hold
    hold.minimumPressDuration = 0.35
    hold.allowableMovement = 10
    hold.cancelsTouchesInView = true
    hold.delegate = coordinator
    hold.addTarget(coordinator, action: #selector(Coordinator.held))
    button.addGestureRecognizer(hold)
    return button
  }

  func updateUIView(_ button: UIButton, context: Context) {
    context.coordinator.update = update
    context.coordinator.hold.isEnabled = canHold
    context.coordinator.tap = tap
    context.coordinator.press = tap == nil ? nil : { pressed = $0 }
    button.menu = menu
    button.showsMenuAsPrimaryAction = menu != nil
    button.isEnabled = enabled
    button.accessibilityLabel = label
    button.accessibilityHint = hint
    button.accessibilityIdentifier = id
    button.accessibilityCustomActions = actions.map { option in
      UIAccessibilityCustomAction(name: option.title) { (_: UIAccessibilityCustomAction) -> Bool in
        option.save(to: store)
        return true
      }
    }
  }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    let hold = RadialHold(target: nil, action: nil)
    var update: ((UIGestureRecognizer.State, CGPoint, CGPoint, CGRect) -> Void)?
    var tap: (() -> Void)?
    var press: ((Bool) -> Void)?

    @objc func held() {
      guard let button = hold.view as? UIButton else { return }
      if hold.state == .began {
        press?(false)
        if button.menu != nil { button.isContextMenuInteractionEnabled = false }
      }
      update?(
        hold.state, hold.origin, hold.location(in: nil), button.convert(button.bounds, to: nil))
      if button.menu != nil, hold.state == .ended || hold.state == .cancelled {
        button.isContextMenuInteractionEnabled = true
      }
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      // Wait for the hold before opening UIButton's menu, not before scrolling.
      otherGestureRecognizer.view === gestureRecognizer.view
    }
  }
}

final class RadialHold: UILongPressGestureRecognizer {
  private(set) var origin = CGPoint.zero

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    if state == .possible, let touch = touches.first { origin = touch.location(in: nil) }
    super.touchesBegan(touches, with: event)
  }
}
