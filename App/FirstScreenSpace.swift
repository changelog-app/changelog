import CoreGraphics

/// How tall Today's first row is at least, so that the log buttons end right above the tab bar.
struct FirstScreenSpace: Equatable {
  static let topInset: CGFloat = 8
  /// How much of the first day shows below the buttons.
  static let peek: CGFloat = 8

  private(set) var visible: CGFloat?
  private var latest: CGFloat?
  private(set) var atTop = true

  /// The list's height between the bars, without the message under it.
  mutating func show(height: CGFloat) {
    guard height > 0 else { return }
    latest = height
    follow()
  }

  /// Away from the top the last height stays: a message must not move the rows someone reads.
  mutating func scroll(atTop: Bool) {
    self.atTop = atTop
    follow()
  }

  /// Nil: no free space. The largest text sizes start with the buttons.
  func rowHeight(accessibilitySize: Bool) -> CGFloat? {
    guard !accessibilitySize, let visible else { return nil }
    return max(0, visible - Self.topInset - Self.peek)
  }

  private mutating func follow() {
    if atTop { visible = latest }
  }
}
