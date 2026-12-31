import UIKit
// swiftlint:disable:next duplicate_imports
import UIKit.UIGestureRecognizerSubclass

#if DEBUG
  import os
#endif

/// Long press judged on the touches' own clock. Touches can reach the app late and in one burst: a system
/// gesture gate or a busy main thread held them (#531 run 50802089963: a 0.5 s press and drag arrived within
/// 6 ms). A wall-clock long press then failed and the button saw a tap, so Stop ended the feed. A timer still
/// begins a live hold on time; late or batched touches count once the finger stayed within reach that long.
/// The gate can also hold a tap's release past that timer (#552 run 50886412028: Bottle and Stop taps in night): a
/// timer-begun hold whose first later touch ended or moved before the duration was no hold. A release then reads as
/// `lateTap`, and the control performs its tap.
final class RadialHoldRecognizer: UIGestureRecognizer {
  var minimumPressDuration: TimeInterval = 0.35
  var allowableMovement: CGFloat = 10
  private(set) var origin = CGPoint.zero
  private(set) var current = CGPoint.zero
  var recognizedCurrentTouch = false
  private(set) var lateTap = false
  /// A finger came down, before anyone knows if it holds.
  var touched: (() -> Void)?
  /// It is over, whatever came of it.
  var released: (() -> Void)?
  private var onTimer = false
  private var touch: UITouch?
  private var downTime: TimeInterval = 0
  private var press = 0
  private var wait: Task<Void, Never>?

  #if DEBUG
    private static let log = Logger(subsystem: "com.kivarsha.changelog", category: "radial")
  #endif

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard touch == nil, touches.count == 1, let first = touches.first else {
      if state == .possible {
        state = .failed
      } else {
        for extra in touches { ignore(extra, for: event) }
      }
      return
    }
    touch = first
    touched?()
    recognizedCurrentTouch = false
    lateTap = false
    onTimer = false
    origin = first.location(in: nil)
    current = origin
    downTime = first.timestamp
    press += 1
    let pressed = press
    let duration = minimumPressDuration
    wait = Task { [weak self] in
      try? await Task.sleep(for: .seconds(duration))
      self?.beginOnTime(pressed)
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch, touches.contains(touch) else { return }
    let active = state == .began || state == .changed
    current = touch.location(in: nil)
    if active {
      let early = onTimer && movedEarly(touch, event: event)
      onTimer = false
      state = early ? .cancelled : .changed
    } else if state == .possible {
      judge(touch, event: event)
    }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch, touches.contains(touch) else { return }
    current = touch.location(in: nil)
    if state == .possible { judge(touch, event: event) }
    switch state {
    case .began, .changed:
      lateTap = onTimer && touch.timestamp - downTime < minimumPressDuration
      #if DEBUG
        if lateTap { Self.log.notice("Radial hold timer met a late tap; performing the tap") }
      #endif
      state = lateTap ? .cancelled : .ended
    case .possible: state = .failed
    default: break
    }
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch, touches.contains(touch) else { return }
    state = state == .began || state == .changed ? .cancelled : .failed
  }

  override func reset() {
    super.reset()
    wait?.cancel()
    wait = nil
    if touch != nil { released?() }
    touch = nil
  }

  private func beginOnTime(_ pressed: Int) {
    guard pressed == press, state == .possible, let touch else { return }
    current = touch.location(in: nil)
    onTimer = reach(current) <= allowableMovement
    state = onTimer ? .began : .failed
  }

  /// Walk the batched samples in order: the hold counts if time ran out before the finger left its reach.
  private func judge(_ touch: UITouch, event: UIEvent) {
    for sample in event.coalescedTouches(for: touch) ?? [touch] {
      let held = sample.timestamp - downTime
      if held >= minimumPressDuration {
        #if DEBUG
          let late = ProcessInfo.processInfo.systemUptime - sample.timestamp
          Self.log.notice("Radial hold judged late: held \(held) s, delivered \(late) s late")
        #endif
        state = .began
        return
      }
      if reach(sample.location(in: nil)) > allowableMovement {
        state = .failed
        return
      }
    }
  }

  private func movedEarly(_ touch: UITouch, event: UIEvent) -> Bool {
    (event.coalescedTouches(for: touch) ?? [touch]).contains { sample in
      sample.timestamp - downTime < minimumPressDuration
        && reach(sample.location(in: nil)) > allowableMovement
    }
  }

  private func reach(_ point: CGPoint) -> CGFloat {
    hypot(point.x - origin.x, point.y - origin.y)
  }
}
