import SwiftUI

/// Where the weight may be from the last weighing to today. Soft on all sides and never outside its limits, so nothing
/// in it looks measured.
struct WeightBandShade: View {
  /// The lower and the upper limit from left to right, or nothing.
  let edges: [[CGPoint]]
  @Environment(\.pebblePalette) private var palette
  private typealias Size = Pebble.Size.Trends

  var body: some View {
    if edges.count == 2, let start = edges[0].first?.x, let end = edges[0].last?.x {
      Canvas { context, _ in
        let fade = GrowthChartLayout.shadeFade(width: end - start)
        // One point wide each, on whole points: no seams.
        for left in stride(from: start.rounded(.up), to: end, by: 1) {
          let top = GrowthMarks.height(of: edges[1], at: left)
          let bottom = GrowthMarks.height(of: edges[0], at: left)
          let slice = CGRect(
            x: left, y: top, width: min(1, end - left), height: max(bottom - top, 0))
          let strength = Self.smooth((end - left) / fade) * Size.shadeOpacity
          context.fill(
            Path(slice),
            with: .linearGradient(
              Gradient(stops: Self.stops(palette.runBar, strength)),
              startPoint: CGPoint(x: left, y: top), endPoint: CGPoint(x: left, y: bottom)))
        }
      }
      .accessibilityHidden(true)
    }
  }

  /// Even in the middle, without a line there.
  private static func stops(_ color: Color, _ strength: Double) -> [Gradient.Stop] {
    stride(from: 0.0, through: 1, by: 0.1).map { place in
      .init(
        color: color.opacity(smooth(min(place, 1 - place) / 0.4) * strength), location: place)
    }
  }

  private static func smooth(_ share: Double) -> Double {
    let part = min(max(share, 0), 1)
    return part * part * (3 - 2 * part)
  }
}

/// Names the shade, once on the screen and once in VoiceOver.
struct WeightBandNote: View {
  @Environment(\.pebblePalette) private var palette
  private static let bottom: CGFloat = 12

  /// Known before it is drawn: the chart above takes the rest.
  static func height(width: CGFloat, _ typeSize: DynamicTypeSize) -> CGFloat {
    let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
    let font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
    let words = (PercentileText.bandLines as NSString).boundingRect(
      with: CGSize(width: width - 2 * Pebble.Spacing.readingInset, height: .infinity),
      options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil)
    return words.height.rounded(.up) + bottom
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      Text(PercentileText.band).lineLimit(1)
      Text(PercentileText.bandLines).fixedSize(horizontal: false, vertical: true)
    }
    .font(Pebble.TypeStyle.meta)
    .foregroundStyle(palette.textSecondary)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Pebble.Spacing.readingInset)
    .padding(.bottom, Self.bottom)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(PercentileText.band)
    .accessibilityAddTraits(.isStaticText)
    .accessibilityIdentifier("weightBandNote")
  }
}
