import Core
import SwiftUI

struct EstimateGapStrip: View {
  let gaps: [FeedEstimateExplanation.Gap]
  // Core flags matching gaps even when the band has too few to affect the estimate.
  let band: FeedEstimateExplanation.Band?

  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
  @ScaledMetric(relativeTo: .caption) private var cellWidth: CGFloat = 40
  @ScaledMetric(relativeTo: .caption) private var barHeight: CGFloat = 56
  @ScaledMetric(relativeTo: .caption) private var labelHeight: CGFloat = 24

  private var maximum: TimeInterval { gaps.map(\.duration).max() ?? 1 }
  private var runs: [Range<Int>] {
    var edges = [0]
    for index in gaps.indices.dropFirst()
    where band != nil && gaps[index].countsForBand != gaps[index - 1].countsForBand {
      edges.append(index)
    }
    edges.append(gaps.count)
    return zip(edges, edges.dropFirst()).map { $0..<$1 }.filter { !$0.isEmpty }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if typeSize.isAccessibilitySize {
        ForEach(gaps.indices, id: \.self) { index in
          VStack(alignment: .leading, spacing: 2) {
            EstimateDuration.text(gaps[index].duration)
            if band != nil && gaps[index].countsForBand {
              bandName.foregroundStyle(palette.textSecondary)
            }
          }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(gapLabel(index))
        }
      } else {
        ScrollView(.horizontal) {
          HStack(alignment: .top, spacing: 0) {
            ForEach(runs, id: \.lowerBound, content: stripRun)
          }
          .padding(.bottom, 4)
        }
        .defaultScrollAnchor(voiceOverEnabled ? .leading : .trailing, for: .initialOffset)
        .accessibilityIdentifier("estimateGapStrip")
      }
      (typeSize.isAccessibilitySize
        ? Text("Oldest to newest · \(FeedEstimate.windowHours) hours")
        : Text("Oldest to newest · hours:minutes · \(FeedEstimate.windowHours) hours"))
        .font(.caption)
        .foregroundStyle(palette.textSecondary)
    }
  }

  private func stripRun(_ run: Range<Int>) -> some View {
    VStack(spacing: 4) {
      HStack(alignment: .bottom, spacing: 0) {
        ForEach(run, id: \.self) { index in
          let duration = gaps[index].duration
          VStack(spacing: 4) {
            Text(
              Duration.seconds((duration / 60).rounded() * 60).formatted(
                .time(pattern: .hourMinute))
            )
            .font(.caption.monospacedDigit())
            Capsule()
              .fill(
                band != nil && gaps[index].countsForBand
                  ? palette.textPrimary : palette.textSecondary
              )
              .frame(width: 16, height: max(2, barHeight * CGFloat(duration / maximum)))
              .accessibilityHidden(true)
          }
          .frame(width: cellWidth, height: barHeight + labelHeight, alignment: .bottom)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(gapLabel(index))
        }
      }
      if band != nil && gaps[run.lowerBound].countsForBand {
        VStack(spacing: 2) {
          Rectangle().fill(palette.textSecondary).frame(height: 1)
          bandName.font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(width: cellWidth * CGFloat(run.count) - 6)
        .accessibilityHidden(true)
      }
    }
  }

  private var bandName: Text {
    switch band {
    case .day: Text("Daytime")
    case .evening: Text("Evening")
    case .overnight: Text("Overnight")
    case nil: Text("")
    }
  }

  private func gapLabel(_ index: Int) -> Text {
    let duration = EstimateDuration.text(gaps[index].duration, spoken: true)
    if band != nil && gaps[index].countsForBand {
      return Text("Gap \(index + 1): \(duration). \(bandName).")
    }
    return Text("Gap \(index + 1): \(duration).")
  }
}
