import SwiftUI

extension Pebble.Size {
  enum SettingsGroup {
    static let rowMinHeight: CGFloat = 56
    static let rowPadding = EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
    static let glyph: CGFloat = 28
    static let gap: CGFloat = 12
    static let headerGap: CGFloat = 4
    static let footnoteGap: CGFloat = 4
    static let sectionGap: CGFloat = 24
  }

  enum LogButtonPreview {
    static let radius: CGFloat = 26
    static let padding: CGFloat = 8
    static let buttonHeight: CGFloat = 44
    static let gap: CGFloat = 4
    static let glyph: CGFloat = 20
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
