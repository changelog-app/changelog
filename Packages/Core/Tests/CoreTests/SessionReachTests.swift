import Foundation
import Testing

@testable import Core

/// A new session is checked against the log on the main thread, several times per drawer and ring.
struct SessionReachTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func feed(_ start: TimeInterval, minutes: Double?) -> [CareEvent] {
    let feed = CareEvent(date: now - start, kind: .nursingStart(side: .left))
    guard let minutes else { return [feed] }
    let stop = CareEvent(
      date: feed.date + minutes * 60, kind: .nursingStop(startID: feed.id))
    return [feed, stop]
  }

  private func pump(_ end: TimeInterval, minutes: Double?) -> CareEvent {
    CareEvent(date: now - end, kind: .pump(amount: nil, duration: minutes.map { $0 * 60 }))
  }

  /// The same answer as without the early stop, also for a feed of 14 hours that began long before the others, and
  /// for a log that grew one event at a time.
  @Test func aLongSessionFarBackStillCounts() async throws {
    let (hour, step) = (3600.0, 1800.0)
    let long = feed(20 * hour, minutes: 14 * 60)
    let short = (0..<30).flatMap { feed(Double($0) * hour + 600, minutes: 5) }
    let pumps = (0..<30).map { pump(Double($0) * hour, minutes: $0 == 20 ? 300 : nil) }
    let events = short + long + pumps + feed(200, minutes: nil)
    try await withJournalFile { url in
      let journal = Journal(url: url)
      for count in [0, 30, short.count + 1, short.count + 2] {
        _ = await journal.timeline(of: Array(events.prefix(count)))
      }
      let grown = await journal.timeline(of: events)
      for timeline in [Timeline(events: events), grown] {
        for start in stride(from: 0, to: 30 * hour, by: step) {
          for length in [0, 60, 2 * hour] {
            let end = now - start
            for value in [
              Entry.nursing(start: end - length, end: end, side: nil),
              .pump(end: end, amount: nil, duration: length),
            ] {
              let span = try #require(CorrectionValidator.interval(value))
              let all = timeline.entries.filter {
                CorrectionValidator.interval($0.value).map(span.overlaps) ?? false
              }
              let reached = timeline.entries(reaching: span.start).filter {
                CorrectionValidator.interval($0.value).map(span.overlaps) ?? false
              }
              #expect(reached == all)
            }
          }
        }
        let inside = now - 10 * hour
        #expect(
          CorrectionValidator.validateTimes(
            .nursing(start: inside, end: inside + 60, side: nil), excluding: UUID(),
            timeline: timeline, now: now) == .overlapsNursing)
      }
    }
  }

  @Test func aCheckDoesNotReadTheWholeLog() {
    let events = (0..<3000).flatMap { feed(Double($0) * 7200 + 1800, minutes: 20) }
    let timeline = Timeline(events: events)
    #expect(timeline.entries.count == 3000)
    #expect(timeline.entries(reaching: now).isEmpty)
    #expect(timeline.entries(reaching: now - 7200).count <= 2)
  }
}
