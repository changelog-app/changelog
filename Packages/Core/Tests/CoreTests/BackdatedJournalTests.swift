import Foundation
import Testing

@testable import Core

struct BackdatedJournalTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  @Test func backdatedNursingStartChecksLatestHistoryAndAllowsTouchingEnd() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { now })
      let start = CareEvent(date: now - 30 * 60, kind: .nursingStart(side: .left))
      let end = CareEvent(date: now - 10 * 60, kind: .nursingStop(startID: start.id))
      let draft = CareEvent(date: now - 15 * 60, kind: .nursingStart(side: .right))
      #expect(
        CorrectionValidator.backdateRejection(for: draft, timeline: .init(events: []), now: now)
          == nil)
      try await journal.append(start)
      try await journal.append(end)
      let timeline = try await Timeline(events: journal.load())
      let rejection = CorrectionValidator.backdateRejection(
        for: draft, timeline: timeline, now: now)
      #expect(rejection?.error == .overlapsNursing)
      #expect(rejection?.boundary == end.date)
      await #expect(throws: JournalError.invalidCorrection(.overlapsNursing)) {
        try await journal.append(draft, validatingBackdate: true)
      }
      #expect(try await journal.load() == [start, end])
      let after = CareEvent(date: end.date, kind: draft.kind)
      #expect(try await journal.append(after, validatingBackdate: true) == .saved)
    }
  }

  @Test func backdatedStopsMustFollowStartAndLastNursingSwitch() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { now })
      let start = CareEvent(date: now - 10 * 60, kind: .nursingStart(side: .left))
      let pump = CareEvent(date: now - 10 * 60, kind: .pumpStart)
      let change = CareEvent(
        date: now - 5 * 60, kind: .nursingSwitch(startID: start.id, side: .right))
      for event in [start, pump, change] { try await journal.append(event) }
      let timeline = try await Timeline(events: journal.load())
      for (kind, boundary) in [
        (CareEvent.Kind.nursingStop(startID: start.id), change.date),
        (.pumpStop(startID: pump.id), pump.date),
      ] {
        for time in [boundary - 1, boundary] {
          let draft = CareEvent(date: time, kind: kind)
          let rejection = CorrectionValidator.backdateRejection(
            for: draft, timeline: timeline, now: now)
          #expect(rejection?.error == .endBeforeStart)
          #expect(rejection?.boundary == boundary)
          await #expect(throws: JournalError.invalidCorrection(.endBeforeStart)) {
            try await journal.append(draft, validatingBackdate: true)
          }
        }
        #expect(
          try await journal.append(
            CareEvent(date: boundary + 1, kind: kind), validatingBackdate: true) == .saved)
      }
      #expect(try await journal.load().count == 5)
    }
  }

  @Test func backdatedPumpPointCannotFallInsideOpenOrClosedPumpSession() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { now })
      let pump = CareEvent(date: now - 20 * 60, kind: .pumpStart)
      let end = CareEvent(date: now - 5 * 60, kind: .pumpStop(startID: pump.id))
      let kind = CareEvent.Kind.pump(amount: Volume(value: 3, unit: .fluidOunces), duration: nil)
      let inside = CareEvent(date: now - 15 * 60, kind: kind)
      try await journal.append(pump)
      await #expect(throws: JournalError.invalidCorrection(.overlapsPump)) {
        try await journal.append(inside, validatingBackdate: true)
      }
      try await journal.append(end)
      await #expect(throws: JournalError.invalidCorrection(.overlapsPump)) {
        try await journal.append(inside, validatingBackdate: true)
      }
      #expect(try await journal.load() == [pump, end])
      #expect(
        try await journal.append(
          CareEvent(date: end.date, kind: kind), validatingBackdate: true) == .saved)
      #expect(try await journal.append(inside) == .saved)
    }
  }

  @Test func correctionRemovesOpenBackdatedStarts() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { now })
      let starts = [
        CareEvent(date: now - 10 * 60, kind: .nursingStart(side: .left)),
        CareEvent(date: now - 5 * 60, kind: .pumpStart),
      ]
      for event in starts { try await journal.append(event, validatingBackdate: true) }
      let events = try await journal.load()
      #expect(Timeline(events: events).openSessions.count == 2)
      for event in starts {
        let observed = Timeline.observedIDs(for: event.id, in: events)
        let correction = CareEvent(
          date: now, kind: .correction(entryID: event.id, replacement: nil, observed: observed))
        #expect(try await journal.append(correction) == .saved)
      }
      let replay = try await Journal(url: url).load()
      #expect(Timeline(events: replay).openSessions.isEmpty)
      #expect(Timeline(events: replay).entries.isEmpty)
    }
  }
}
