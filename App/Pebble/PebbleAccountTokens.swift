import SwiftUI

extension Pebble.Size {
  enum SettingsRow {
    static let minHeight: CGFloat = 64
    static let radius: CGFloat = 22
    static let chip: CGFloat = 34
    static let gap: CGFloat = 12
    static let paddingHorizontal: CGFloat = 12
  }

  enum AccountActionRow {
    static let minHeight: CGFloat = 56
    static let radius: CGFloat = 22
    static let chip: CGFloat = 34
    static let paddingLeading: CGFloat = 12
    static let paddingTrailing: CGFloat = 14
  }

  enum InfoTray {
    static let radius: CGFloat = 34
    static let rowMinHeight: CGFloat = 66
    static let rowPaddingVertical: CGFloat = 10
    static let rowPaddingHorizontal: CGFloat = 16
    static let chip: CGFloat = 34
    static let separatorInset: CGFloat = 62
  }

  enum AccountStatusCard {
    static let radius: CGFloat = 34
    static let padding = EdgeInsets(top: 16, leading: 18, bottom: 18, trailing: 18)
    static let chip: CGFloat = 40
    static let bodyTopGap: CGFloat = 10
  }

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

  static let accountBlockGap: CGFloat = 20
  static let captionGap: CGFloat = 8
  static let disabledOpacity = 0.4
}
