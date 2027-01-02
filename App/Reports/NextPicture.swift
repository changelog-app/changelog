import UIKit

/// Calls back with the first picture after this one.
@MainActor
final class NextPicture: NSObject {
  private let action: () -> Void

  private init(_ action: @escaping () -> Void) { self.action = action }

  static func run(_ action: @escaping () -> Void) {
    // The link keeps its target until it ends.
    CADisplayLink(target: NextPicture(action), selector: #selector(shown)).add(
      to: .main, forMode: .common)
  }

  @objc private func shown(_ link: CADisplayLink) {
    link.invalidate()
    action()
  }
}

/// How late the pictures come while the list scrolls. Only looks while it does.
@MainActor
final class ScrollWatch: NSObject {
  private var link: CADisplayLink?
  private var due: CFTimeInterval?
  private var start: CFTimeInterval = 0
  private var late: CFTimeInterval = 0

  /// - Returns: False if it already looks.
  func begin() -> Bool {
    guard link == nil else { return false }
    (due, start, late) = (nil, CACurrentMediaTime(), 0)
    link = CADisplayLink(target: self, selector: #selector(shown))
    link?.add(to: .main, forMode: .common)
    return true
  }

  /// Milliseconds late per second. Nil for less than half a second: one late picture would be all of it.
  func end() -> Int? {
    guard link != nil else { return nil }
    stop()
    let seconds = CACurrentMediaTime() - start
    return seconds >= 0.5 ? Int((late / seconds * 1000).rounded()) : nil
  }

  /// Without a result: the app left the screen, and no picture comes there.
  func stop() {
    link?.invalidate()
    link = nil
  }

  @objc private func shown(_ link: CADisplayLink) {
    if let due { late += max(0, link.timestamp - due) }
    due = link.targetTimestamp
  }
}
