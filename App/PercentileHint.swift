import Core
import SwiftUI

/// What percentiles still need. Only once the birth details were read, and never again after someone put it away.
enum PercentileHint: Equatable {
  case both, birthDate, sex

  /// One yes or no on this iPhone, whatever log it shows.
  static let hiddenKey = "percentileHintHidden"

  init?(birth: BirthDetailsState, hasMeasurement: Bool, hidden: Bool) {
    guard birth.wasRead, hasMeasurement, !hidden else { return nil }
    switch (birth.values.birthDate, birth.values.sex) {
    case (nil, nil): self = .both
    case (nil, _): self = .birthDate
    case (_, nil): self = .sex
    default: return nil
    }
  }

  var sentence: String {
    let missing =
      switch self {
      case .both: "birth date and sex"
      case .birthDate: "birth date"
      case .sex: "sex"
      }
    return "Set \(missing) to see growth percentiles."
  }

  /// The drawer it opens.
  var field: BirthDetailField { self == .sex ? .sex : .birthDate }

  static func reset(in defaults: UserDefaults) { defaults.removeObject(forKey: hiddenKey) }
}

struct PercentileHintRow: View {
  let hint: PercentileHint
  let saveFailed: Bool
  let open: () -> Void
  let hide: () -> Void
  @Environment(\.pebblePalette) private var palette

  /// Known before it is drawn: the chart above takes the rest.
  static func height(
    _ hint: PercentileHint, width: CGFloat, _ typeSize: DynamicTypeSize
  ) -> CGFloat {
    let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
    let font = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
    let words = (hint.sentence as NSString).boundingRect(
      with: CGSize(width: width - 116, height: .infinity), options: .usesLineFragmentOrigin,
      attributes: [.font: font], context: nil)
    return max(Pebble.Size.Trends.hintHeight, words.height.rounded(.up) + 16)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 0) {
        Button(action: open) {
          HStack(spacing: 12) {
            Text(hint.sentence)
              .font(Pebble.TypeStyle.trendsLabel)
              .multilineTextAlignment(.leading)
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(Pebble.TypeStyle.meta)
          }
          .padding(.vertical, 8)
          .frame(minHeight: Pebble.Size.Trends.hintHeight)
          .contentShape(Rectangle())
        }
        .accessibilityLabel(hint.sentence)
        .accessibilityIdentifier("percentileHint")
        Button(action: hide) {
          Image(systemName: "xmark").font(Pebble.TypeStyle.meta)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .frame(minWidth: Pebble.Size.minTapTarget, minHeight: Pebble.Size.minTapTarget)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Hide percentile hint")
        .accessibilityIdentifier("hidePercentileHint")
      }
      .buttonStyle(.plain)
      .foregroundStyle(palette.logButtonGlyph)
      if saveFailed {
        Text(BirthDetailsState.saveFailedText)
          .font(Pebble.TypeStyle.meta)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.bottom, 12)
          .accessibilityIdentifier("percentileHintFailed")
      }
    }
    .padding(.leading, Pebble.Spacing.readingInset)
    .padding(.trailing, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(palette.surfaceRecessed)
  }
}
