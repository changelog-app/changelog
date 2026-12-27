import Core
import SwiftUI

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
