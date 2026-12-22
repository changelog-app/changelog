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

  private var estimatedTime: String? {
    guard case .around(let date) = result.estimate else { return nil }
    return time(date)
  }

  var cardTitle: Text {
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

  var anchorSentence: Text? {
    guard let anchor = evidence.anchor else { return nil }
    return anchor == evidence.latestStart
      ? Text("The last feed started at \(clock(anchor)).")
      : Text("The last feed group started at \(clock(anchor)).")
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

  func learned(spoken: Bool) -> Text {
    guard let overall = evidence.overallMedian, let band = evidence.band else { return Text("") }
    let count = evidence.countedStarts.count
    let overallGap = EstimateDuration.text(overall, spoken: spoken)
    if let median = evidence.bandMedian, let interval = evidence.interval {
      let medianGap = EstimateDuration.text(median, spoken: spoken)
      let finalGap = EstimateDuration.text(interval, spoken: spoken)
      return Text(
        """
        Across \(count) feeds, the typical gap was \(overallGap). \
        For \(evidence.bandGapCount) gaps \(bandPhrase(band)), it was \(medianGap). \
        The last feed group started \(bandPhrase(band)), so we count that median twice \
        and the overall median once, giving \(finalGap).
        """)
    }
    let bandCount =
      evidence.bandGapCount == 1
      ? Text("Only one gap started \(bandPhrase(band)).")
      : Text("Only \(evidence.bandGapCount) gaps started \(bandPhrase(band)).")
    return Text(
      """
      \(bandCount) \
      We used the typical gap of \(overallGap) across all \(count) feeds.
      """)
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
    case .tooFewFeeds:
      String(
        localized:
          """
          Automatic needs at least \(FeedEstimate.minimumFeedCount) feeds in \(FeedEstimate.windowHours) hours \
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

  func clock(_ date: Date) -> String {
    isToday(date) ? time(date) : formatted(date, as: .init(date: .abbreviated, time: .shortened))
  }

  var startsCaption: String {
    let starts = evidence.countedStarts
    return !starts.isEmpty && starts.allSatisfy(isToday)
      ? String(localized: "Feed starts today") : String(localized: "Feed starts")
  }

  func startLabel(_ date: Date) -> String {
    let time = time(date)
    if let day = startDay(date, spoken: true) {
      return String(localized: "Feed start, \(day) at \(time)")
    }
    return String(localized: "Feed start, \(time)")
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

  private func bandPhrase(_ band: FeedEstimateExplanation.Band) -> Text {
    switch band {
    case .day: Text("during the day")
    case .evening: Text("in the evening")
    case .overnight: Text("overnight")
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
