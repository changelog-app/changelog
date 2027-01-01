import CoreGraphics

extension Pebble {
  /// The saved message and the failed saves. Both float over the page.
  enum Message {
    static let height: CGFloat = 60
    static let button: CGFloat = 44
    static let buttonPadding: CGFloat = 12
    static let leading: CGFloat = 24
    static let trailing: CGFloat = 16
    static let gap: CGFloat = 8
    static let aboveLogButtons: CGFloat = 16
    static let aboveFooter: CGFloat = 11
    /// At accessibility sizes the text scrolls in this height, above both buttons.
    static let largeText: CGFloat = 104
    static let largeButton: CGFloat = 60
    static let largePadding: CGFloat = 6
    static let largeHeight = largeText + gap + largeButton + 2 * largePadding
    static let fade = 0.2
  }
}
