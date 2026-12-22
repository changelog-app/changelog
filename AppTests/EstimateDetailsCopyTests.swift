import Core
import Foundation
import Testing

struct EstimateDetailsCopyTests {
  private func copy(
    _ starts: [Int], now: Int = 12 * 60, minutes: Int = 180,
    source: EstimateDetailsCopy.FallbackSource = .defaultInterval
  ) -> EstimateDetailsCopy {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let date = Date(timeIntervalSinceReferenceDate: Double(now * 60))
    let events = starts.map {
      CareEvent(
        date: Date(timeIntervalSinceReferenceDate: Double($0 * 60)), kind: .bottle(amount: nil))
    }
    return EstimateDetailsCopy(
      result: Summary(events: events).nextFeedEstimate(
        preference: .automatic(fallbackMinutes: minutes), now: date, calendar: calendar),
      now: date, calendar: calendar, timeZone: .gmt, fallbackSource: source,
      locale: Locale(identifier: "en_US"))
  }

  @Test func sparseCopyUsesCompactTitleAndLastFixedInterval() {
    let details = copy([660, 685, 720], minutes: 150, source: .lastFixed)
    #expect(details.fallbackHeading(spoken: false) == "Why 2h\u{00a0}30min?")
    #expect(details.fallbackHeading(spoken: true).hasPrefix("Why 2 hours"))
    #expect(details.fallbackHeading(spoken: true).hasSuffix("30 minutes?"))
    #expect(
      details.learningReason(spoken: false)
        == "Automatic needs at least 6 feeds in 48 hours to estimate a gap from recent feeds.")
    #expect(
      details.fallback(spoken: false)
        == "For now, it adds your last fixed interval of 2h\u{00a0}30min to the latest feed start.")
    #expect(details.mergeSentence == "Two starts less than 30 minutes apart counted as one feed.")
  }

  @Test(arguments: [
    (EstimateDetailsCopy.FallbackSource.defaultInterval, "Why the default 3h?", "the default 3h"),
    (.lastFixed, "Why 3h?", "your last fixed interval of 3h"),
    (.unknown, "Why 3h?", "the fallback interval of 3h"),
  ])
  func longGapCopyUsesConfirmedSource(
    source: EstimateDetailsCopy.FallbackSource, heading: String, name: String
  ) {
    let details = copy(Array(stride(from: -1380, through: 720, by: 300)), source: source)
    #expect(details.fallbackHeading(spoken: false) == heading)
    #expect(
      details.learningReason(spoken: false)
        == """
        The typical gap of 5h exceeds 4h\u{00a0}30min. \
        We counted 8 feeds. Long gaps need 10 for an estimate from recent feeds.
        """)
    #expect(
      details.fallback(spoken: false)
        == "With fewer than 10 feeds, Automatic adds \(name) to the latest feed start.")
  }

  @Test func startsOnlyUseDatePrefixesOutsideToday() throws {
    let details = copy([-30, 120])
    let yesterday = try #require(details.evidence.countedStarts.first)
    let today = try #require(details.evidence.countedStarts.last)
    #expect(details.startsCaption == "Feed starts")
    #expect(details.startDay(yesterday) == "Dec 31")
    #expect(details.startDay(today) == nil)
    let labels = [yesterday, today].map {
      details.startLabel($0).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    #expect(labels == ["Feed start, December 31 at 11:30 PM", "Feed start, 2:00 AM"])
    #expect(copy([120]).startsCaption == "Feed starts today")
    #expect(copy([]).startsCaption == "Feed starts")
  }
}
