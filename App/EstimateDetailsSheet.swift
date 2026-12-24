import Core
import SwiftUI

struct EstimateDetailsSheet: View {
  let copy: EstimateDetailsCopy
  let store: QuickLogStore
  let openSettings: () -> Void

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @AccessibilityFocusState private var headingFocused: Bool

  private var evidence: FeedEstimateExplanation { copy.evidence }

  var body: some View {
    LogSheet(title: "Next feed estimate", store: store, canCancel: true, cancelLabel: "Close") {
      VStack(alignment: .leading, spacing: 24) {
        overview
        switch copy.result.basis {
        case .learned: learnedDetails
        case .learning: learningDetails
        case .fixed:
          sentence(copy.fixed(spoken: false), spoken: copy.fixed(spoken: true))
        case nil:
          Text("There’s no feed start to count from yet.")
          if let minutes = evidence.fixedMinutes {
            sentence(
              Text("Setting: \(copy.duration(minutes, spoken: false))"),
              spoken: Text("Setting: \(copy.duration(minutes, spoken: true))"))
          } else {
            Text("Setting: Automatic")
          }
        }
      }
      .font(.subheadline)
      .accessibilityIdentifier("estimateDetails")
      .task { headingFocused = true }
      #if DEBUG && targetEnvironment(simulator)
        .task { await QAHooks.startNursingOnEstimateRequest(store) }
      #endif
    } actions: {
      Button(action: openSettings) {
        Text("Estimate settings")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(palette.logButtonGlyph)
          .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(PebbleButtonStyle())
      .accessibilityIdentifier("estimateSettings")
    }
  }

  private var overview: some View {
    VStack(spacing: 4) {
      copy.heading
        .font(.system(.title, design: .rounded).bold())
        .accessibilityAddTraits(.isHeader)
        .accessibilityFocused($headingFocused)
      if let anchor = evidence.anchor, let spoken = copy.anchorSentence {
        let label = anchor == evidence.latestStart ? Text("Start") : Text("Group start")
        if let interval = evidence.interval ?? intervalFromPreference {
          let visual = Text("\(label): \(copy.clock(anchor)) + \(EstimateDuration.text(interval))")
          sentence(visual, spoken: Text(spoken))
            .foregroundStyle(palette.textSecondary)
        }
      }
    }
    .monospacedDigit()
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
  }

  private var intervalFromPreference: TimeInterval? {
    (evidence.fixedMinutes ?? evidence.fallbackMinutes).map { Double($0) * 60 }
  }

  private var learnedDetails: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Gaps between \(evidence.countedStarts.count) feeds")
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .background { palette.surfaceRecessed.padding(.horizontal, -Pebble.Spacing.readingInset) }
      EstimateGapStrip(gaps: evidence.gaps, band: evidence.bandMedian == nil ? nil : evidence.band)
      automaticParagraphs
        .accessibilitySortPriority(1)
    }
  }

  private var learningDetails: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(copy.fallbackHeading(spoken: false))
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(Text(copy.fallbackHeading(spoken: true)))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .background { palette.surfaceRecessed.padding(.horizontal, -Pebble.Spacing.readingInset) }
      if let overall = evidence.overallMedian, let cutoff = evidence.longGapCutoff {
        longGapStats(overall: overall, cutoff: cutoff)
      } else {
        EstimateStartStrip(copy: copy)
      }
      automaticParagraphs.foregroundStyle(palette.textSecondary)
    }
  }

  private var automaticParagraphs: some View {
    let visual = copy.automaticParagraphs(spoken: false)
    let spoken = copy.automaticParagraphs(spoken: true)
    return VStack(alignment: .leading, spacing: 12) {
      ForEach(visual.indices, id: \.self) { index in
        sentence(Text(visual[index]), spoken: Text(spoken[index]))
      }
    }
    .accessibilityElement(children: .contain)
  }

  private func longGapStats(overall: TimeInterval, cutoff: TimeInterval) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      stat(
        Text("Feeds in \(FeedEstimate.windowHours) hours"),
        value: Text("\(evidence.countedStarts.count)"),
        spoken: Text(
          "We counted \(evidence.countedStarts.count) feeds in \(FeedEstimate.windowHours) hours."))
      stat(
        Text("Typical gap"), value: EstimateDuration.text(overall),
        spoken: Text("The typical gap was \(EstimateDuration.text(overall, spoken: true))."))
      stat(
        Text("Extra checks above"), value: EstimateDuration.text(cutoff),
        spoken: Text(
          "Extra checks apply when the typical gap is above \(EstimateDuration.text(cutoff, spoken: true))."
        ))
    }
  }

  private func stat(_ label: Text, value: Text, spoken: Text) -> some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(spacing: 8))
    return layout {
      label.frame(maxWidth: .infinity, alignment: .leading)
      value.bold().monospacedDigit()
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spoken)
  }

  private func sentence(_ visual: Text, spoken: Text) -> some View {
    visual.accessibilityLabel(spoken)
  }
}
