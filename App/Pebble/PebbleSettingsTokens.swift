import SwiftUI

extension Pebble.Size {
  enum SettingsGroup {
    static let radius: CGFloat = 26
    static let rowMinHeight: CGFloat = 64
    static let rowPadding = EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 14)
    static let chip: CGFloat = 34
    static let gap: CGFloat = 12
    static let separatorInset: CGFloat = 58
    static let headerLeading: CGFloat = 12
    static let headerGap: CGFloat = 8
    static let footnoteGap: CGFloat = 8
    static let sectionGap: CGFloat = 28
  }

  enum PebbleSwitch {
    static let width: CGFloat = 63
    static let height: CGFloat = 28
    static let knobWidth: CGFloat = 37
    static let knobHeight: CGFloat = 24
    static let inset: CGFloat = 2
    static let offStroke: CGFloat = 1.5
    static let offStrokeIncreaseContrast: CGFloat = 2
    static let offKnobStroke: CGFloat = 1
  }
}
