import SwiftUI
import UIKit

/// One number with its unit, typed where it stands. The number is a field at all times, so nothing
/// moves when typing starts.
struct SheetNumberField<Focus: Hashable>: View {
  let name: String
  @Binding var text: String
  let prompt: String
  let unit: String
  let color: Color
  var keyboard = UIKeyboardType.decimalPad
  var stacksUnit = false
  let focus: FocusState<Focus?>.Binding
  let target: Focus
  let issue: String?
  let identifier: String

  @Environment(\.pebblePalette) private var palette
  @ScaledMetric(relativeTo: .largeTitle) private var numberSize = Pebble.Size.AmountStepper.value
  @ScaledMetric(relativeTo: .title3) private var unitSize = Pebble.Size.AmountStepper.unit

  private var focused: Bool { focus.wrappedValue == target }

  var body: some View {
    let layout =
      stacksUnit
      ? AnyLayout(VStackLayout(spacing: 4))
      : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 4))
    layout {
      Text(text.isEmpty ? prompt : text)
        .lineLimit(1)
        .hidden()
        .accessibilityHidden(true)
        .overlay {
          TextField(
            name, text: $text, prompt: Text(prompt).foregroundStyle(palette.textSecondary)
          )
          .keyboardType(keyboard)
          .focused(focus, equals: target)
          // Room for the caret after the last digit.
          .padding(.trailing, -4)
          .accessibilityLabel(name)
          .accessibilityHint(issue ?? "")
          .accessibilityIdentifier(identifier)
          .accessibilityAction(.escape) { endTyping() }
        }
        .font(.system(size: numberSize, weight: .bold).monospacedDigit())
        .foregroundStyle(color)
        .overlay(alignment: .bottom) {
          if focused { palette.runBar.frame(height: 3).accessibilityHidden(true) }
        }
      Text(unit).font(.system(size: unitSize, weight: .semibold))
        .foregroundStyle(palette.textSecondary)
        .fixedSize()
        .accessibilityHidden(true)
    }
    .frame(minWidth: 44, minHeight: Pebble.Size.AmountStepper.stepButton)
    .contentShape(Rectangle())
    .onTapGesture { focus.wrappedValue = target }
    .onChange(of: focused) {
      if focused { selectTypedText() }
    }
  }
}

/// Closes the keyboard. Call it before a control changes the value: the field writes its text back when it ends.
@MainActor func endTyping() {
  _ = UIApplication.shared.sendAction(
    #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// The first digit replaces the number. Later, because the tap that starts typing also places the caret.
@MainActor func selectTypedText() {
  DispatchQueue.main.async {
    _ = UIApplication.shared.sendAction(
      #selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
  }
}

extension View {
  /// A tap anywhere but in a text field closes the keyboard, and still does its own work.
  func endsTypingOnTap() -> some View { gesture(TapWatch(action: endTyping)) }
}

/// Sees every tap that isn't in a text field, also the few that `onTapGesture` misses while the keyboard moves.
struct TapWatch: UIGestureRecognizerRepresentable {
  let action: @MainActor () -> Void

  func makeUIGestureRecognizer(context: Context) -> TapWatcher { TapWatcher(action: action) }

  func updateUIGestureRecognizer(_ recognizer: TapWatcher, context: Context) {
    recognizer.action = action
  }
}

/// Never recognizes a tap: that leaves it to the control under it.
final class TapWatcher: UIGestureRecognizer {
  var action: @MainActor () -> Void
  private var start: CGPoint?

  init(action: @escaping @MainActor () -> Void) {
    self.action = action
    super.init(target: nil, action: nil)
    cancelsTouchesInView = false
    delaysTouchesEnded = false
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch = touches.first, let touched = touch.view,
      !sequence(first: touched, next: \.superview).contains(where: { $0 is UITextInput })
    else {
      state = .failed
      return
    }
    start = touch.location(in: nil)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    if let start, let end = touches.first?.location(in: nil) {
      let moved = hypot(end.x - start.x, end.y - start.y)
      if moved < 10 { action() }
    }
    state = .failed
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }

  override func reset() { start = nil }
}
