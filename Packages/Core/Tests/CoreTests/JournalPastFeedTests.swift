import Foundation
import Testing

@testable import Core

struct JournalPastFeedTests {
  @Test func pastFeedWritesLinkedEventsAndRejectsOverlapsAndDuplicates() async throws {
    try await withJournalFile { url in
      let now = Date(timeIntervalSinceReferenceDate: 600)
      let journal = Journal(url: url, now: { now })
      let start = CareEvent(date: now.addingTimeInterval(-180), kind: .nursingStart(side: .left))
      let stop = CareEvent(date: now.addingTimeInterval(-60), kind: .nursingStop(startID: start.id))
      try await journal.appendPastFeed(start: start, stop: stop)
      let stored = try await journal.load()
      #expect(stored == [start, stop])
      #expect(
        Timeline(events: stored).entries == [
          TimelineEntry(
            id: start.id, value: .nursing(start: start.date, end: stop.date, side: .left))
        ])
      let bytes = try Data(contentsOf: url)
      await #expect(throws: JournalError.duplicateEvent) {
        try await journal.appendPastFeed(start: start, stop: stop)
      }
      let overlapping = CareEvent(date: start.date, kind: .nursingStart(side: nil))
      await #expect(throws: JournalError.invalidCorrection(.overlapsNursing)) {
        try await journal.appendPastFeed(
          start: overlapping,
          stop: CareEvent(date: stop.date, kind: .nursingStop(startID: overlapping.id)))
      }
      await #expect(throws: JournalError.invalidCorrection(.overlapsNursing)) {
        try await journal.append(overlapping)
      }
      let future = CareEvent(
        date: now.addingTimeInterval(1), kind: .nursingStop(startID: overlapping.id))
      await #expect(throws: JournalError.invalidCorrection(.inFuture)) {
        try await journal.appendPastFeed(start: overlapping, stop: future)
      }
      #expect(try Data(contentsOf: url) == bytes)

      let running = CareEvent(date: now, kind: .nursingStart(side: nil))
      try await journal.append(running)
      let touching = CareEvent(date: stop.date, kind: .nursingStart(side: nil))
      await #expect(throws: JournalError.invalidCorrection(.overlapsNursing)) {
        try await journal.appendPastFeed(
          start: touching, stop: CareEvent(date: now, kind: .nursingStop(startID: touching.id)))
      }
      #expect(try await journal.load() == [start, stop, running])
    }
  }

  @Test func failedPastFeedReadBackLeavesAClosedPair() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url) { _, _ in Data() }
      let now = Date.now
      let start = CareEvent(date: now.addingTimeInterval(-120), kind: .nursingStart(side: .both))
      let stop = CareEvent(date: now, kind: .nursingStop(startID: start.id))
      await #expect(throws: JournalError.verificationFailed) {
        try await journal.appendPastFeed(start: start, stop: stop)
      }
      let recovered = try await journal.load(recovering: start)
      #expect(recovered == [start, stop])
      #expect(Summary(events: recovered).openNursing == nil)
    }
  }
}
