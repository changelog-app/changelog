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

/// The room between the top of the footer and the bottom of the screen.
struct FooterSpace: Equatable {
  /// All of the footer: the pages scroll clear of it.
  var footer: CGFloat = 0
  var offline: CGFloat = 0
  /// From the status bar to the home indicator.
  var page: CGFloat = 0
  var hasHomeIndicator = true

  /// The bar reaches into the room of the home indicator, like the system's.
  var barBottom: CGFloat {
    hasHomeIndicator ? -Pebble.Size.BottomBar.sink : Pebble.Size.BottomBar.lift
  }

  /// Between the status bar and the footer as if no feed ran, so that Start and Stop change nothing that follows it.
  var idleHeight: CGFloat {
    max(0, page - Pebble.Size.BottomBar.height - barBottom - offline)
  }
}
