#if DEBUG && targetEnvironment(simulator)
  import Core
  import SwiftUI
  import WidgetKit

  struct QAWidgetReference {
    let smallFrame: [CGFloat] = [164.33, 164.33]
    let smallContent: [CGFloat] = [128.26, 128.26]
    let mediumFrame: [CGFloat] = [349.67, 164.33]
    let mediumContent: [CGFloat] = [313.59, 128.26]
    let largeFrame: [CGFloat] = [349.67, 365]
    let largeContent: [CGFloat] = [313.59, 328.93]
    let rectangularContent: [CGFloat] = [148, 58]

    func home(_ family: WidgetFamily) -> (CGSize, EdgeInsets) {
      let (frame, content) =
        switch family {
        case .systemSmall: (smallFrame, smallContent)
        case .systemLarge: (largeFrame, largeContent)
        default: (mediumFrame, mediumContent)
        }
      let horizontal = (frame[0] - content[0]) / 2
      let vertical = (frame[1] - content[1]) / 2
      return (
        CGSize(width: frame[0], height: frame[1]),
        EdgeInsets(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal)
      )
    }

    func practice(
      _ updated: Date, palette: PebblePalette, home face: PebblePalette
    ) -> some View {
      let snapshot = WidgetSnapshot(
        practiceRunningFeedStart: nil, lastFeedStart: updated - 240, lastDiaper: updated - 900,
        generatedAt: updated)
      let (frame, margins) = home(.systemSmall)
      return VStack(spacing: 24) {
        CareWidgetFace(
          content: .ready(snapshot), now: updated + 60, family: .systemSmall, palette: face
        )
        .padding(margins)
        .frame(width: frame.width, height: frame.height)
        .background(face.surfaceRaised)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("smallWidgetFace")
        CareWidgetFace(
          content: .ready(snapshot), now: updated + 60, family: .accessoryRectangular,
          palette: palette
        )
        .frame(width: rectangularContent[0], height: rectangularContent[1])
        .accessibilityIdentifier("lockWidgetFace")
      }
    }
  }
#endif
