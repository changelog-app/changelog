import SwiftUI

extension Pebble {
  /// Same as `firstRun` in `pebble-tokens.json`.
  enum FirstRun {
    static let segmentHeight: CGFloat = 6
    static let segmentGap: CGFloat = 8
    static let segmentsBottom: CGFloat = 14
    static let heading: CGFloat = 25
    static let body: CGFloat = 18
    static let note: CGFloat = 16
    static let small: CGFloat = 15
    static let cardTitle: CGFloat = 21
    static let unitTitle: CGFloat = 24
    static let headingGap: CGFloat = 8
    static let bandPadding: CGFloat = 10
    static let pillPadding: CGFloat = 14
    static let pillGap: CGFloat = 10
    static let cardGap: CGFloat = 12
    static let cardPadding = EdgeInsets(top: 28, leading: 8, bottom: 28, trailing: 8)
    static let unitPadding = EdgeInsets(top: 22, leading: 8, bottom: 22, trailing: 8)
    static let cardIcon: CGFloat = 62
    static let cardIconGap: CGFloat = 20
    static let iconStroke: CGFloat = 2.4
    static let selectedStroke: CGFloat = 2
    static let art: CGFloat = 336
    static let artStroke: CGFloat = 5
    static let practiceTop: CGFloat = 62
    static let practiceHeight: CGFloat = 368
    static let practiceBelowGrid: CGFloat = 18
    static let marker: CGFloat = 38
    static let markerStroke: CGFloat = 3
    static let markerOpacity = 0.64
    static let press: Duration = .milliseconds(350)
  }

  /// The lighthouse of the app icon. The same in light and dark.
  enum Lighthouse {
    static let beam = Color(rgb: 0xF2A04A)
    static let ledge = Color(rgb: 0x22264F)
    static let tower = [Color(rgb: 0xE8DCCB), Color(rgb: 0xC4B096)]
    static let daymark = [Color(rgb: 0xCE7644), Color(rgb: 0x9C4E26)]
    static let waistband = Color(rgb: 0xE8A878, opacity: 0.75)
    static let clay = Color(rgb: 0xB0582A)
    static let lamp = [Color(rgb: 0xFFE3B0), Color(rgb: 0xF29C3A)]
    static let outline = Color(rgb: 0xFFBD61)
    static let glow = Color(rgb: 0xFFB447)
    static let lit = Gradient(stops: [
      .init(color: Color(rgb: 0xDC7628), location: 0),
      .init(color: Color(rgb: 0xFFBA48), location: 0.42),
      .init(color: Color(rgb: 0xFFF1AC), location: 0.58),
      .init(color: Color(rgb: 0xE38B2D), location: 1),
    ])
    static let unlitOpacity = 0.15
    static let stillOpacity = 0.56
  }
}
