import SwiftUI
import UIKit

extension Pebble {
  struct WidgetDayLine {
    let width, height: CGFloat
    let feedChip, diaperChip: CGFloat
    let lift, labelHeight: CGFloat
    let aroundNowRing: CGFloat

    var silhouette: Bool { feedChip < 15 }

    static let small = WidgetDayLine(
      width: 132, height: 40, feedChip: 14, diaperChip: 13, lift: 3, labelHeight: 0,
      aroundNowRing: 12)
    static let medium = WidgetDayLine(
      width: 318, height: 54, feedChip: 18, diaperChip: 16, lift: 4, labelHeight: 13,
      aroundNowRing: 17)
    static let large = WidgetDayLine(
      width: 294, height: 104, feedChip: 22, diaperChip: 20, lift: 6, labelHeight: 13,
      aroundNowRing: 21)
    static let pastWidth: CGFloat = 2, futureWidth: CGFloat = 1.2
    static let futureDash: [CGFloat] = [2, 3]
    static let tickHeight: CGFloat = 5, tickWidth: CGFloat = 1.1
    static let tickOpacityPast = 0.4, tickOpacityFuture = 0.2
    static let stemWidth: CGFloat = 1.4
    static let chipRing: CGFloat = 1.5
    static let chipGlyphRatio: CGFloat = 0.62
    static let clusterCountRatio: CGFloat = 0.56
    static let runBarRatio: CGFloat = 0.3, runBarMin: CGFloat = 4
    static let nowDotRatio: CGFloat = 0.18, nowDotMin: CGFloat = 3
    static let estimateMarkerInset: CGFloat = 1.5
    static let estimateDash: [CGFloat] = [2.6, 2]
    static let labelEveryHours = 3
    static let labelNowClearance: TimeInterval = 50 * 60
  }

  struct HeadChip {
    let small: CGFloat = 18
    let medium: CGFloat = 32
    let large: CGFloat = 40
  }

  struct Hero {
    let small: CGFloat = 17
    let medium: CGFloat = 24
    let large: CGFloat = 26
    let unitScale: CGFloat = 0.5
  }

  struct Counter {
    let chip: CGFloat = 26
    let gap: CGFloat = 7
    let columnGap: CGFloat = 4
    let number: CGFloat = 19
    let stripPadding: CGFloat = 8
  }

  struct LockLine {
    let height: CGFloat = 36
    let inset: CGFloat = 5
    let pastWidth: CGFloat = 1.6
    let futureWidth: CGFloat = 1.1
    let futureDash: [CGFloat] = [2, 3]
    let tickHeight: CGFloat = 5
    let stemWidth: CGFloat = 1
    let lift: CGFloat = 3.2
    let feedRadius: CGFloat = 3.3
    let diaperRadius: CGFloat = 2.9
    let runningWidth: CGFloat = 4
    let runningRadius: CGFloat = 4.4
    let estimateRadius: CGFloat = 3.6
    let estimateWidth: CGFloat = 1.1
    let estimateDash: [CGFloat] = [2, 1.6]
    let nowRadius: CGFloat = 2.7
    let aroundNowRing: CGFloat = 10
  }

  enum QuickLogWidget {
    static let smallTile: CGFloat = 62, smallRadius: CGFloat = 18, smallGlyph: CGFloat = 24
    static let mediumRadius: CGFloat = 20, mediumGlyph: CGFloat = 20
  }

  struct NextFeedComparison {
    let narrow: CGFloat = 140
    let reference: CGFloat = 147
    let wide: CGFloat = 172
    let height: CGFloat = 72
  }

  enum Widget {
    static let lockLine = LockLine()
    static let nextFeedComparison = NextFeedComparison()
    static let smallestText: CGFloat = 9
    static let tight: CGFloat = 3
    static let chipGap: CGFloat = 10
    static let flexMinSmallMedium: CGFloat = 8, flexMinLarge: CGFloat = 12
    static let titleGap: CGFloat = 8
    static let buttonGap: CGFloat = 8
    static let headChip = HeadChip()
    static let hero = Hero()
    static let counter = Counter()
    static let dynamicTypeCap: DynamicTypeSize = .xxLarge
  }
}

extension Pebble.Widget {
  /// The scale a text of this size may shrink to, never below `smallestText` (decision on #671).
  static func shrink(to scale: CGFloat, from points: CGFloat) -> CGFloat {
    min(1, max(scale, smallestText / points))
  }
}

private struct WidgetShrink: ViewModifier {
  @Environment(\.dynamicTypeSize) private var typeSize
  let scale: CGFloat
  let style: UIFont.TextStyle

  func body(content: Content) -> some View {
    let traits = UITraitCollection(preferredContentSizeCategory: .init(typeSize))
    let points = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).pointSize
    content.minimumScaleFactor(Pebble.Widget.shrink(to: scale, from: points))
  }
}

extension View {
  /// `style` is the text's own font style.
  func widgetShrink(to scale: CGFloat, _ style: UIFont.TextStyle) -> some View {
    modifier(WidgetShrink(scale: scale, style: style))
  }
}
