import SwiftUI

extension Pebble.Size {
  enum Trends {
    static let bandHeight: CGFloat = 48
    static let switchWidth: CGFloat = 158
    /// With "All time"
    static let growthSwitchWidth: CGFloat = 200
    static let underline: CGFloat = 3
    static let keyHeight: CGFloat = 44
    static let swatch: CGFloat = 14
    static let plotHeight: CGFloat = 100
    static let growthPlotHeight: CGFloat = 270
    /// On the smallest iPhone
    static let growthPlotMinHeight: CGFloat = 164
    /// At accessibility text sizes, and taller if its words need it
    static let growthPlotLargeHeight: CGFloat = 316
    /// Keeps points at both ends whole
    static let growthInset: CGFloat = 12
    static let hintHeight: CGFloat = 56
    /// The band with Stop nursing above the tab bar
    static let stopReserve: CGFloat = 56
    static let axisWidth: CGFloat = 39
    static let dateWidth: CGFloat = 24
    static let dayLabelHeight: CGFloat = 30
    static let footnoteHeight: CGFloat = 26
    static let footerHeight: CGFloat = 54
    static let columnWidth: CGFloat = 24
    static let monthColumnGap: CGFloat = 3
    static let columnRadius: CGFloat = 3
    static let selectionRadius: CGFloat = 6
    static let outline: CGFloat = 2
    static let stripe: CGFloat = 6
    static let lineWidth: CGFloat = 3
    static let curveWidth: CGFloat = 1
    static let dot: CGFloat = 11
    /// The estimate in its middle. It fades to nothing at its limits and at today.
    static let shadeOpacity: CGFloat = 0.36
    static let shadeFade: CGFloat = 24
    static let timeWidth: CGFloat = 74
    static let rowDateWidth: CGFloat = 54
  }
}

extension Pebble.TypeStyle {
  static let trendsValue = Font.largeTitle.weight(.heavy)
  static let trendsRange = Font.headline.weight(.bold)
  static let trendsLabel = Font.callout.weight(.medium)
  static let trendsRow = Font.body.weight(.medium)
  /// Under a date, narrow enough for its column
  static let trendsTime = Font.caption.weight(.medium)
  static let trendsScale = Font.footnote.weight(.medium)
}
