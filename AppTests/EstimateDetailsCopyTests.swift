import Core
import Foundation
import SwiftUI
import Testing
import Vision

@MainActor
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

  @Test(arguments: [
    ("2026-12-21T13:10:00-05:00", "4:10 PM"),
    ("2026-12-21T23:00:00-05:00", "2:00 AM"),
    ("2027-03-14T00:30:00-05:00", "4:30 AM"),
  ])
  func cardAndHeroOmitDate(start: String, expected: String) throws {
    let start = try Date(start, strategy: .iso8601)
    let timeZone = try #require(TimeZone(identifier: "America/New_York"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = Locale(identifier: "en_US")
    calendar.timeZone = timeZone
    let now = start.addingTimeInterval(1800)
    let summary = Summary(events: [CareEvent(date: start, kind: .bottle(amount: nil))])
    let result = summary.nextFeedEstimate(preference: .fixed(180), now: now, calendar: calendar)
    let copy = EstimateDetailsCopy(
      result: result, now: now, calendar: calendar, timeZone: timeZone, fallbackSource: .unknown)

    let card = try renderedText(copy.cardTitle)
    let hero = try renderedText(copy.heading)
    #expect(card == "Next feed estimate: around \(expected)")
    #expect(hero == "Around \(expected)")
    for fragment in ["Dec", "Mar", "2026", "2027", " at "] {
      #expect(!card.contains(fragment))
      #expect(!hero.contains(fragment))
    }
  }

  private func renderedText(_ text: Text) throws -> String {
    let renderer = ImageRenderer(
      content: text.font(.system(size: 24)).foregroundStyle(.black)
        .fixedSize().padding().background(.white))
    renderer.scale = 3
    let image = try #require(renderer.cgImage)
    let request = VNRecognizeTextRequest()
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
