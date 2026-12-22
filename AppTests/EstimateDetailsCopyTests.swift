import Core
import Foundation
import SwiftUI
import Testing
import Vision

@MainActor
struct EstimateDetailsCopyTests {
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
