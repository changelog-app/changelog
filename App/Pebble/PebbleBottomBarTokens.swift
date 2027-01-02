import CoreGraphics

extension Pebble.Size {
  enum BottomBar {
    static let height: CGFloat = 62
    static let margin: CGFloat = 24
    static let gap: CGFloat = 12
    static let inset: CGFloat = 4
    static let add: CGFloat = 58
    static let plus: CGFloat = 24
    static let symbol: CGFloat = 18
    static let symbolHeight: CGFloat = 24
    static let label: CGFloat = 10
    /// Into the room of the home indicator
    static let sink: CGFloat = 13
    /// Above the edge of a screen without one
    static let lift: CGFloat = 7
    static let fade: CGFloat = 18
  }
}
