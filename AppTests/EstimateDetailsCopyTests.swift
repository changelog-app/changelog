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
        == "Automatic needs at least 6 feeds in 72 hours to estimate a gap from recent feeds.")
    #expect(
      details.fallback(spoken: false)
        == "For now, it adds your last fixed interval of 2h\u{00a0}30min to the latest feed start.")
    #expect(details.mergeSentence == "Two starts less than 30 minutes apart counted as one feed.")
    #expect(
      details.automaticParagraphs(spoken: false) == [
        """
        Automatic needs at least 6 feeds in 72 hours to estimate a gap from recent feeds. \
        Two starts less than 30 minutes apart counted as one feed.
        """,
        "For now, it adds your last fixed interval of 2h\u{00a0}30min to the latest feed start.",
      ])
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
    #expect(
      details.automaticParagraphs(spoken: false) == [
        details.learningReason(spoken: false), details.fallback(spoken: false),
      ])
  }

  @Test(arguments: [false, true])
  func weightedAndOverallCopyUseTwoParagraphs(merged: Bool) {
    let start = 13 * 60 + 10
    let weighted = [995, 825, 665, 515, 375, 255, 130, 0].map { start - $0 }
    let overall = [750, 600, 450, 300, 150, 0].map { start - $0 }
    let merge = merged ? " Two starts less than 30 minutes apart counted as one feed." : ""
    let minute = "\u{00a0}"
    let cases = [
      (
        weighted,
        [
          "The typical gap was 2h\(minute)20min overall and 2h\(minute)5min for daytime starts.\(merge)",
          "The last feed started in the daytime, so we count the daytime median twice and the overall median once.",
        ]
      ),
      (
        overall,
        [
          "Only 2 gaps started in the daytime.\(merge)",
          "We used the typical gap of 2h\(minute)30min across all 6 feeds.",
        ]
      ),
    ]
    for (starts, expected) in cases {
      let extra = merged ? [starts[0] + 5] : []
      let details = copy(starts + extra, now: start)
      #expect(details.automaticParagraphs(spoken: false) == expected)
      let spoken = details.automaticParagraphs(spoken: true)
      #expect(spoken.count == 2)
      #expect(spoken.contains { $0.contains("hours") && $0.contains("minutes") })
    }
  }

  @Test(arguments: [false, true])
  func fallbackKeepsTwoParagraphsForEveryReason(merged: Bool) {
    let cases = [
      ([0, 150], "Automatic needs at least 6 feeds"),
      (Array(stride(from: 0, through: 2400, by: 300)), "Long gaps need 10"),
      (
        [1260, 1290, 1320, 1350, 1640, 1930, 2700, 2990, 3280, 4140],
        "Only 2 gaps started outside overnight hours"
      ),
      (
        Array(stride(from: 0, through: 2700, by: 300)),
        "Even outside overnight hours, the typical gap was above"
      ),
    ]
    for (starts, reason) in cases {
      var starts = starts
      if merged { starts.append(starts[0] + 5) }
      let details = copy(starts, now: starts.max() ?? 0, source: .unknown)
      for spoken in [false, true] {
        let paragraphs = details.automaticParagraphs(spoken: spoken)
        #expect(paragraphs.count == 2)
        #expect(paragraphs.first?.contains(reason) == true)
        #expect(paragraphs.first?.contains("counted as one feed.") == merged)
        #expect(paragraphs.last?.contains("the fallback interval of 3") == true)
      }
    }
  }

  @Test func reasonsNameTheNumberThatApplies() {
    let now = 72 * 60
    let few = copy((0..<8).map { $0 * now / 7 }, now: now, minutes: 480)
    #expect(few.learningReason(spoken: false).contains("at least 9 feeds in 72 hours"))
    let long = copy((0..<14).map { $0 * now / 13 }, now: now)
    #expect(long.learningReason(spoken: false).contains("Long gaps need 15"))
    #expect(long.fallback(spoken: false).hasPrefix("With fewer than 15 feeds"))
  }

  @Test func startsOnlyUseDatePrefixesOutsideToday() throws {
    let details = copy([-30, 120])
    let yesterday = try #require(details.evidence.countedStarts.first)
    let today = try #require(details.evidence.countedStarts.last)
    #expect(details.startsCaption == "Feed starts")
    #expect(details.startDay(yesterday) == "Dec 31")
    #expect(details.startDay(today) == nil)
    #expect(normalized(details.clock(yesterday)) == "Dec 31 at 11:30 PM")
    #expect(normalized(details.clock(yesterday, spoken: true)) == "December 31 at 11:30 PM")
    #expect(normalized(details.clock(today)) == "2:00 AM")
    let beforeMidnight = copy([-30], now: 30)
    #expect(
      normalized(try #require(beforeMidnight.anchorSentence))
        == "The last feed started on December 31 at 11:30 PM.")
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
    let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    return normalized(recognized.joined(separator: " "))
  }

  private func normalized(_ value: String) -> String {
    value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}

@MainActor
struct EstimateSettingsTests {
  @Test func automaticStartsWithoutWritingAndKeepsFixedChoice() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = SettingsPreferences(defaults: defaults)
    #expect(preferences.estimatePreference == .automatic(fallbackMinutes: 180))
    #expect(preferences.estimateFallbackSource == .defaultInterval)
    #expect(defaults.object(forKey: "nextFeedIntervalMinutes") == nil)
    for _ in 0..<2 {
      preferences.estimateEnabled = false
      #expect(defaults.object(forKey: "nextFeedLastFixedMinutes") == nil)
      preferences.estimateEnabled = true
      #expect(preferences.estimatePreference == .automatic(fallbackMinutes: 180))
      #expect(preferences.estimateFallbackSource == .unknown)
    }
    preferences.fixedInterval = 150
    preferences.fixedInterval = nil
    for _ in 0..<2 {
      preferences.estimateEnabled = false
      let relaunched = SettingsPreferences(defaults: defaults)
      relaunched.estimateEnabled = true
      #expect(relaunched.estimatePreference == .automatic(fallbackMinutes: 150))
      #expect(relaunched.estimateFallbackSource == .lastFixed)
    }
  }

  @Test(arguments: [("fixed", true), ("fixed", false), ("automatic", true)])
  func legacyIntervalTracksFixedProvenance(mode: String, turnOff: Bool) throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(mode, forKey: "nextFeedEstimateMode")
    defaults.set(195, forKey: "nextFeedIntervalMinutes")
    let preferences = SettingsPreferences(defaults: defaults)
    if turnOff {
      preferences.estimateEnabled = false
      #expect(preferences.estimatePreference == .off)
    } else {
      preferences.fixedInterval = nil
    }
    if mode == "automatic" {
      #expect(defaults.object(forKey: "nextFeedLastFixedMinutes") == nil)
    }
    let relaunched = SettingsPreferences(defaults: defaults)
    relaunched.estimateEnabled = true
    #expect(relaunched.estimatePreference == .automatic(fallbackMinutes: 195))
    #expect(relaunched.estimateFallbackSource == (mode == "fixed" ? .lastFixed : .unknown))
  }

  @Test func mismatchedStoredIntervalDoesNotClaimTheFixedPick() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = SettingsPreferences(defaults: defaults)
    preferences.fixedInterval = 150
    preferences.fixedInterval = nil
    defaults.set(195, forKey: "nextFeedIntervalMinutes")
    #expect(SettingsPreferences(defaults: defaults).estimateFallbackSource == .unknown)
  }

  @Test func automaticRetainsLegacyIntervalForDowngrade() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(150, forKey: "nextFeedIntervalMinutes")
    let preferences = SettingsPreferences(defaults: defaults)
    preferences.fixedInterval = nil
    #expect(preferences.estimatePreference == .automatic(fallbackMinutes: 150))
    let legacyMinutes = defaults.integer(forKey: "nextFeedIntervalMinutes")
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let summary = Summary(events: [CareEvent(date: start, kind: .bottle(amount: nil))])
    #expect(summary.nextFeedEstimate(intervalMinutes: legacyMinutes) == .around(start + 9000))
  }
}
