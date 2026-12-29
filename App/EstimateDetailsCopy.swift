import Core
import SwiftUI

struct EstimateDetailsCopy {
  enum FallbackSource { case defaultInterval, lastFixed, unknown }

  let result: FeedEstimate
  let now: Date
  let calendar: Calendar
  let timeZone: TimeZone
  let fallbackSource: FallbackSource
  var locale: Locale?

  var evidence: FeedEstimateExplanation { result.explanation }

  var stage: EstimateStage { result.stage(now: now) }

  private var estimatedTime: String? {
    guard case .around(let date) = result.estimate else { return nil }
    return time(date)
  }

  var cardTitle: Text {
    if stage != .upcoming {
      return Text("Next feed estimate: around \(Text("now").bold())")
    }
    if let estimatedTime {
      return Text("Next feed estimate: around \(Text(estimatedTime).bold())")
    }
    return Text("Next feed estimate: after the first feed")
  }

  var cardLabel: Text {
    guard let note = footnote(spoken: true) else { return cardTitle }
    return Text("\(cardTitle). \(note)")
  }

  func footnote(spoken: Bool = false) -> Text? {
    if case .noFeed(let since) = stage {
      return Text("No feed logged since \(clock(since, spoken: spoken))")
    }
    return source(spoken: spoken)
  }

  private func source(spoken: Bool) -> Text? {
    switch result.basis {
    case .learned:
      Text("Based on recent feeds.")
    case .learning:
      Text("Using \(intervalText(evidence.fallbackMinutes, spoken: spoken)) as a fallback.")
    case .fixed:
      Text("Every \(intervalText(evidence.fixedMinutes, spoken: spoken)), from your setting.")
    case nil:
      nil
    }
  }

  private func intervalText(_ minutes: Int?, spoken: Bool) -> String {
    let minutes = minutes ?? 0
    return spoken ? DurationText.spoken(minutes: minutes) : DurationText.compact(minutes: minutes)
  }

  var heading: Text {
    guard let estimatedTime else { return Text("After the first feed") }
    return Text("Around \(estimatedTime)")
  }

  var anchorSentence: String? {
    guard let anchor = evidence.anchor else { return nil }
    let clock = clock(anchor, spoken: true)
    switch (anchor == evidence.latestStart, isToday(anchor)) {
    case (true, true): return String(localized: "The last feed started at \(clock).")
    case (true, false): return String(localized: "The last feed started on \(clock).")
    case (false, true): return String(localized: "The last feed group started at \(clock).")
    case (false, false): return String(localized: "The last feed group started on \(clock).")
    }
  }

  var mergeSentence: String? {
    guard evidence.mergedStartCount > 0 else { return nil }
    return evidence.mergedStartCount == 1
      ? String(localized: "Two starts less than 30 minutes apart counted as one feed.")
      : String(
        localized:
          """
          Starts less than 30 minutes from the first counted as one feed. \
          This grouped \(evidence.mergedStartCount) extra starts.
          """)
  }

  func automaticParagraphs(spoken: Bool) -> [String] {
    let paragraphs: (String, String)
    switch result.basis {
    case .learned:
      guard let overall = evidence.overallMedian, let band = evidence.band else { return [] }
      paragraphs = learnedParagraphs(overall: overall, band: band, spoken: spoken)
    case .learning:
      paragraphs = (learningReason(spoken: spoken), fallback(spoken: spoken))
    case .fixed, nil:
      return []
    }
    let first = mergeSentence.map { paragraphs.0 + " " + $0 } ?? paragraphs.0
    return [first, paragraphs.1]
  }

  private func learnedParagraphs(
    overall: TimeInterval, band: FeedEstimateExplanation.Band, spoken: Bool
  ) -> (String, String) {
    let count = evidence.countedStarts.count
    let overallGap = EstimateDuration.string(overall, spoken: spoken)
    let timing = bandPhrase(band)
    if let median = evidence.bandMedian {
      let medianGap = EstimateDuration.string(median, spoken: spoken)
      let band = band.localizedName
      let typical = String(
        localized: "The typical gap was \(overallGap) overall and \(medianGap) for \(band) starts.")
      let weighting =
        evidence.anchor == evidence.latestStart
        ? String(
          localized:
            "The last feed started \(timing), so we count the \(band) median twice and the overall median once."
        )
        : String(
          localized:
            "The last feed group started \(timing), so we count the \(band) median twice and the overall median once."
        )
      return (typical, weighting)
    }
    let matching =
      evidence.bandGapCount == 1
      ? String(localized: "Only one gap started \(timing).")
      : String(localized: "Only \(evidence.bandGapCount) gaps started \(timing).")
    return (
      matching,
      String(localized: "We used the typical gap of \(overallGap) across all \(count) feeds.")
    )
  }

  func fallbackHeading(spoken: Bool) -> String {
    let interval = fallbackDuration(spoken: spoken)
    if evidence.longGapCutoff != nil, fallbackSource == .defaultInterval {
      return String(localized: "Why the default \(interval)?")
    }
    return String(localized: "Why \(interval)?")
  }

  func learningReason(spoken: Bool) -> String {
    let reason = failedCheck(spoken: spoken)
    guard let overall = evidence.overallMedian, let cutoff = evidence.longGapCutoff else {
      return reason
    }
    let gap = EstimateDuration.string(overall, spoken: spoken)
    let limit = EstimateDuration.string(cutoff, spoken: spoken)
    return String(localized: "The typical gap of \(gap) exceeds \(limit). \(reason)")
  }

  private func failedCheck(spoken: Bool) -> String {
    switch evidence.learningReason {
    case .tooFewFeeds(_, let need):
      String(
        localized:
          """
          Automatic needs at least \(need) feeds in \(FeedEstimate.windowHours) hours \
          to estimate a gap from recent feeds.
          """)
    case .longGapsTooFewFeeds(let count, let need):
      String(
        localized:
          "We counted \(count) feeds. Long gaps need \(need) for an estimate from recent feeds.")
    case .longGapsTooFewDaytimeGaps(1, let need):
      String(localized: "Only one gap started outside overnight hours. Automatic needs \(need).")
    case .longGapsTooFewDaytimeGaps(let count, let need):
      String(
        localized: "Only \(count) gaps started outside overnight hours. Automatic needs \(need).")
    case .longGapsDaytimeTooLong(let cutoff):
      String(
        localized:
          "Even outside overnight hours, the typical gap was above \(EstimateDuration.string(cutoff, spoken: spoken))."
      )
    case nil:
      ""
    }
  }

  func fallback(spoken: Bool) -> String {
    let interval = fallbackDuration(spoken: spoken)
    let source: String
    switch fallbackSource {
    case .lastFixed: source = String(localized: "your last fixed interval of \(interval)")
    case .defaultInterval: source = String(localized: "the default \(interval)")
    case .unknown: source = String(localized: "the fallback interval of \(interval)")
    }
    if case .longGapsTooFewFeeds(_, let need) = evidence.learningReason {
      return String(
        localized:
          "With fewer than \(need) feeds, Automatic adds \(source) to the latest feed start.")
    }
    return String(localized: "For now, it adds \(source) to the latest feed start.")
  }

  private func fallbackDuration(spoken: Bool) -> String {
    EstimateDuration.string(Double(evidence.fallbackMinutes ?? 0) * 60, spoken: spoken)
  }

  func fixed(spoken: Bool) -> Text {
    Text(
      "Your setting adds \(duration(evidence.fixedMinutes, spoken: spoken)) to the last feed start."
    )
  }

  func duration(_ minutes: Int?, spoken: Bool) -> Text {
    EstimateDuration.text(Double(minutes ?? 0) * 60, spoken: spoken)
  }

  func isToday(_ date: Date) -> Bool {
    calendar.isDate(date, inSameDayAs: now)
  }

  func clock(_ date: Date, spoken: Bool = false) -> String {
    let time = time(date)
    guard let day = startDay(date, spoken: spoken) else { return time }
    return String(localized: "\(day) at \(time)")
  }

  var startsCaption: String {
    let starts = evidence.countedStarts
    return !starts.isEmpty && starts.allSatisfy(isToday)
      ? String(localized: "Feed starts today") : String(localized: "Feed starts")
  }

  func startLabel(_ date: Date) -> String {
    String(localized: "Feed start, \(clock(date, spoken: true))")
  }

  func time(_ date: Date) -> String {
    formatted(date, as: .init(time: .shortened))
  }

  func startDay(_ date: Date, spoken: Bool = false) -> String? {
    guard !isToday(date) else { return nil }
    let style = spoken ? Date.FormatStyle.dateTime.month(.wide) : .dateTime.month(.abbreviated)
    return formatted(date, as: style.day())
  }

  private func formatted(_ date: Date, as format: Date.FormatStyle) -> String {
    var style = format
    style.calendar = calendar
    style.timeZone = timeZone
    style.locale = locale ?? calendar.locale ?? .autoupdatingCurrent
    return date.formatted(style)
  }

  private func bandPhrase(_ band: FeedEstimateExplanation.Band) -> String {
    switch band {
    case .day: String(localized: "in the daytime")
    case .evening: String(localized: "in the evening")
    case .overnight: String(localized: "overnight")
    }
  }
}

extension FeedEstimateExplanation.Band {
  fileprivate var localizedName: String {
    switch self {
    case .day: String(localized: "daytime")
    case .evening: String(localized: "evening")
    case .overnight: String(localized: "overnight")
    }
  }
}

enum EstimateDuration {
  static func text(_ seconds: TimeInterval, spoken: Bool = false) -> Text {
    Text(verbatim: string(seconds, spoken: spoken))
  }

  static func string(_ seconds: TimeInterval, spoken: Bool) -> String {
    let rounded = (seconds / 60).rounded()
    guard let total = Int(exactly: rounded) else {
      return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes]))
    }
    if spoken {
      return Duration.seconds(Double(total) * 60)
        .formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }
    let (hours, minutes) = total.quotientAndRemainder(dividingBy: 60)
    if hours == 0 { return String(localized: "\(minutes)min") }
    if minutes == 0 { return String(localized: "\(hours)h") }
    return String(localized: "\(hours)h\u{00a0}\(minutes)min")
  }
}
