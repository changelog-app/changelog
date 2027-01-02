import CoreGraphics

/// How tall Today's first row is at least, so that the log buttons end right above the footer.
struct FirstScreenSpace: Equatable {
  /// The row at the very top, to scroll back to.
  static let topInset: CGFloat = 1
  /// How much of the first day shows below the buttons.
  static let peek: CGFloat = 8

  private(set) var visible: CGFloat?
  private var latest: CGFloat?
  private(set) var atTop = true

  /// The list's height between the bars. A message floats over it.
  mutating func show(height: CGFloat) {
    guard height > 0 else { return }
    latest = height
    follow()
  }

  /// Away from the top the last height stays: a footer that grows must not move the rows someone reads.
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

/// What stands at the bottom of every page: Offline, Stop and Switch, and below them the system's tab bar.
struct FooterSpace: Equatable {
  /// Offline, Stop and Switch. The pages add it to what the bar takes from them by itself.
  var controls: CGFloat = 0
  var offline: CGFloat = 0
  /// From the status bar to the home indicator.
  var page: CGFloat = 0
  /// Under the bar: the room of the home indicator.
  var home: CGFloat = 0
  /// What a page loses at the bottom to the bar and the home indicator. Measured inside a page.
  var inset: CGFloat = 0

  var bar: CGFloat { max(0, inset - home) }

  /// All of it: messages stand above.
  var footer: CGFloat { controls + bar }

  /// Between the status bar and the footer as if no feed ran, so that Start and Stop change nothing that follows it.
  /// Zero until the bar is measured.
  var idleHeight: CGFloat { inset > 0 ? max(0, page - bar - offline) : 0 }
}
