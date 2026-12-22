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
      VStack(alignment: .leading, spacing: 16) {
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
          sentence(visual, spoken: spoken)
            .foregroundStyle(palette.textSecondary)
        }
      }
    }
    .monospacedDigit()
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
    .padding(.horizontal, Pebble.Spacing.estimatePaddingHorizontal)
    .padding(.vertical, Pebble.Spacing.estimatePaddingVertical)
    .modifier(EstimateBox.EstimateOutline())
  }

  private var intervalFromPreference: TimeInterval? {
    (evidence.fixedMinutes ?? evidence.fallbackMinutes).map { Double($0) * 60 }
  }

  private var learnedDetails: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Gaps between \(evidence.countedStarts.count) feeds")
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
      EstimateGapStrip(gaps: evidence.gaps, band: evidence.bandMedian == nil ? nil : evidence.band)
        .padding(12)
        .background(
          palette.surfaceRecessed, in: RoundedRectangle(cornerRadius: Pebble.Radius.estimateBox))
      sentence(copy.learned(spoken: false), spoken: copy.learned(spoken: true))
        .accessibilitySortPriority(1)
      copy.mergeSentence
    }
  }

  private var learningDetails: some View {
    VStack(alignment: .leading, spacing: 10) {
      copy.fallbackHeading(spoken: false)
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(copy.fallbackHeading(spoken: true))
      if let overall = evidence.overallMedian, let cutoff = evidence.longGapCutoff {
        longGapStats(overall: overall, cutoff: cutoff)
      } else {
        startsTray
      }
      Group {
        sentence(copy.learningReason(spoken: false), spoken: copy.learningReason(spoken: true))
        sentence(copy.fallback(spoken: false), spoken: copy.fallback(spoken: true))
        copy.mergeSentence
      }
      .foregroundStyle(palette.textSecondary)
    }
  }

  private func longGapStats(overall: TimeInterval, cutoff: TimeInterval) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      stat(
        Text("Feeds in \(FeedEstimate.windowHours) hours"),
        value: Text("\(evidence.countedStarts.count)"),
        spoken: Text(
          "We counted \(evidence.countedStarts.count) feeds in \(FeedEstimate.windowHours) hours."))
      Divider()
      stat(
        Text("Typical gap"), value: EstimateDuration.text(overall),
        spoken: Text("The typical gap was \(EstimateDuration.text(overall, spoken: true))."))
      Divider()
      stat(
        Text("Extra checks above"), value: EstimateDuration.text(cutoff),
        spoken: Text(
          "Extra checks apply when the typical gap is above \(EstimateDuration.text(cutoff, spoken: true))."
        ))
    }
    .padding(12)
    .background(
      palette.surfaceRecessed, in: RoundedRectangle(cornerRadius: Pebble.Radius.estimateBox))
  }

  private func stat(_ label: Text, value: Text, spoken: Text) -> some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
      : AnyLayout(HStackLayout(spacing: 8))
    return layout {
      label.frame(maxWidth: .infinity, alignment: .leading)
      value.bold().monospacedDigit()
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spoken)
  }

  private var startsTray: some View {
    let count = evidence.countedStarts.count
    let allToday = evidence.countedStarts.allSatisfy(copy.isToday)
    return VStack(alignment: .leading, spacing: 10) {
      (count == 1
        ? Text("1 feed in \(FeedEstimate.windowHours) hours")
        : Text("\(count) feeds in \(FeedEstimate.windowHours) hours"))
        .font(.subheadline.weight(.semibold))
      if typeSize.isAccessibilitySize {
        verticalStarts
      } else {
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .top, spacing: 8) {
            ForEach(evidence.countedStarts, id: \.self) { date in
              start(date, vertical: false, reserveDate: !allToday)
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity)
            }
          }
          verticalStarts
        }
      }
      (allToday ? Text("Feed starts today") : Text("Feed starts"))
        .font(.caption)
        .foregroundStyle(palette.textSecondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(
      palette.surfaceRecessed, in: RoundedRectangle(cornerRadius: Pebble.Radius.estimateBox))
  }

  private var verticalStarts: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(evidence.countedStarts, id: \.self) { date in
        start(date, vertical: true, reserveDate: false)
      }
    }
  }

  private func start(_ date: Date, vertical: Bool, reserveDate: Bool) -> some View {
    let today = copy.isToday(date)
    let time = copy.time(date)
    let layout =
      vertical ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 4))
    return layout {
      Circle()
        .fill(palette.textPrimary)
        .frame(width: 12, height: 12)
        .accessibilityHidden(true)
      VStack(alignment: vertical ? .leading : .center, spacing: 0) {
        if !today {
          Text(copy.startDay(date))
            .foregroundStyle(palette.textSecondary)
            .accessibilityHidden(true)
        } else if reserveDate {
          Text(" ").hidden()
        }
        Text(time)
          .accessibilityLabel(
            today
              ? Text("Feed start, \(time)")
              : Text("Feed start, \(copy.startDay(date, spoken: true)) at \(time)"))
      }
      .font(.caption.monospacedDigit())
    }
  }

  private func sentence(_ visual: Text, spoken: Text) -> some View {
    visual.accessibilityLabel(spoken)
  }
}
