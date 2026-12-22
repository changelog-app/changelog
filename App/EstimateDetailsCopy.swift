import Core
import SwiftUI

struct EstimateDetailsCopy {
  enum FallbackSource { case defaultInterval, lastFixed, unknown }

  let result: FeedEstimate
  let now: Date
  let calendar: Calendar
  let timeZone: TimeZone
  let fallbackSource: FallbackSource

  var evidence: FeedEstimateExplanation { result.explanation }

  private var estimatedTime: String? {
    guard case .around(let date) = result.estimate else { return nil }
    return clock(date, dateStyle: .omitted)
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

  var mergeSentence: Text? {
    guard evidence.mergedStartCount > 0 else { return nil }
    return evidence.mergedStartCount == 1
      ? Text("Two starts less than 30 minutes apart counted as one feed.")
      : Text(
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

  func learningReason(spoken: Bool) -> Text {
    switch evidence.learningReason {
    case .tooFewFeeds:
      Text(
        """
        Automatic needs at least \(FeedEstimate.minimumFeedCount) feeds in \(FeedEstimate.windowHours) hours \
        to estimate a gap from recent feeds.
        """)
    case .longGapsTooFewFeeds(let count, let need):
      if spoken {
        Text("Long gaps need \(need) for an estimate from recent feeds.")
      } else {
        Text("We counted \(count) feeds. Long gaps need \(need) for an estimate from recent feeds.")
      }
    case .longGapsTooFewDaytimeGaps(1, let need):
      Text("Only one gap started outside overnight hours. Automatic needs \(need).")
    case .longGapsTooFewDaytimeGaps(let count, let need):
      Text("Only \(count) gaps started outside overnight hours. Automatic needs \(need).")
    case .longGapsDaytimeTooLong(let cutoff):
      Text(
        "Even outside overnight hours, the typical gap was above \(EstimateDuration.text(cutoff, spoken: spoken))."
      )
    case nil:
      Text("")
    }
  }

  func fallback(spoken: Bool) -> Text {
    let interval = duration(evidence.fallbackMinutes, spoken: spoken)
    switch fallbackSource {
    case .lastFixed: return Text("We used your last fixed interval of \(interval).")
    case .defaultInterval: return Text("We used the default of \(interval).")
    case .unknown: return Text("We used the fallback interval of \(interval).")
    }
  }

  func fixed(spoken: Bool) -> Text {
    Text(
      "Your setting adds \(duration(evidence.fixedMinutes, spoken: spoken)) to the last feed start."
    )
  }

  func duration(_ minutes: Int?, spoken: Bool) -> Text {
    EstimateDuration.text(Double(minutes ?? 0) * 60, spoken: spoken)
  }

  func clock(_ date: Date, relativeTo reference: Date? = nil) -> String {
    let sameDay = calendar.isDate(date, inSameDayAs: reference ?? now)
    return clock(date, dateStyle: sameDay ? .omitted : .abbreviated)
  }

  private func clock(_ date: Date, dateStyle: Date.FormatStyle.DateStyle) -> String {
    var style = Date.FormatStyle(
      date: dateStyle, time: .shortened, locale: calendar.locale ?? .autoupdatingCurrent)
    style.calendar = calendar
    style.timeZone = timeZone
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
    let rounded = (seconds / 60).rounded()
    guard let total = Int(exactly: rounded) else {
      return Text(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes])))
    }
    if spoken {
      return Text(
        Duration.seconds(Double(total) * 60)
          .formatted(.units(allowed: [.hours, .minutes], width: .wide)))
    }
    let (hours, minutes) = total.quotientAndRemainder(dividingBy: 60)
    if hours == 0 { return Text("\(minutes)min") }
    if minutes == 0 { return Text("\(hours)h") }
    return Text("\(hours)h\u{00a0}\(minutes)min")
  }
}
