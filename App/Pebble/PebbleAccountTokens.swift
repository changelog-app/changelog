import SwiftUI

extension Pebble.Size {
  enum AppleButton {
    static let height: CGFloat = 50
    static let minHeight: CGFloat = 44
    static let maxHeight: CGFloat = 92
  }

  enum DestructiveButton {
    static let height: CGFloat = 60
    static let nightOutline: CGFloat = 2
    static let sideMargin: CGFloat = 16
    static let bottomGap: CGFloat = 16
  }

  enum BusyRow {
    static let minHeight: CGFloat = 44
    static let gap: CGFloat = 10
  }

  static let captionGap: CGFloat = 8
  static let disabledOpacity = 0.4
}
