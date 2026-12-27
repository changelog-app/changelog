import Core
import SwiftUI

struct NursingBothSidesDot: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    let diameter: CGFloat = typeSize.isAccessibilitySize ? 30 : 14
    Circle().fill(palette.logButtonGlyph)
      .frame(width: diameter, height: diameter)
      .accessibilityHidden(true)
  }
}

struct NursingSplitDetail: View {
  let split: NursingSplit
  var alignment: HorizontalAlignment = .leading
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let lines = FeedText.nursingSplitLines(split)
    Group {
      if typeSize.isAccessibilitySize {
        VStack(alignment: alignment, spacing: 0) {
          Text(lines.left)
          Text(lines.right)
        }
      } else {
        Text(lines.inline)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityHidden(true)
  }
}
