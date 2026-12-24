#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// A partner's event stamped before a correction can arrive after it. The correction names what
  /// its author had seen, so what it didn't name still counts.
  struct LateArrivalTests {
    private let began = Date(
      timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 3600).rounded())
    private let mine = UUID()
    private let partner = UUID()

    /// Both phones have `shared`. The partner acts first, this phone corrects without having seen
    /// it, then the partner's events arrive.
    private func corrected(
      _ shared: [CareEvent], partner late: CareEvent.Kind, to replacements: [Entry]
    ) async throws -> (Timeline, entry: UUID) {
      var clock = began
      func line(_ event: CareEvent) throws -> String {
        try #require(String(data: Journal.line(for: event), encoding: .utf8))
      }
      func stamped(_ event: CareEvent) -> CareEvent {
        clock += 60
        return event.stamped(.init(wall: Int64(clock.timeIntervalSince1970 * 1000), counter: 0))
      }
      let entry = try #require(shared.first?.id)
      var result: Timeline?
      try await withJournalFile { url in
        let journal = Journal(url: url)
        _ = try await journal.merge(shared.map { try line(stamped($0)) })
        let arriving = stamped(CareEvent(date: began + 300, kind: late, by: partner))
        for replacement in replacements {
          let seen = try await Timeline.observedIDs(for: entry, in: journal.load())
          try await journal.append(
            CareEvent(
              kind: .correction(entryID: entry, replacement: replacement, observed: seen), by: mine)
          )
        }
        let correction = try #require(try await journal.load().last)
        #expect(Timeline.precedes(arriving, correction))
        #expect(try await journal.merge([line(arriving)]).appended == 1)
        result = try await Timeline(events: journal.load())
      }
      return (try #require(result), entry)
    }

    @Test func partnersAmountIsKept() async throws {
      let start = CareEvent(date: began, kind: .pumpStart, by: mine)
      let stop = CareEvent(date: began + 600, kind: .pumpStop(startID: start.id), by: mine)
      let amount = Volume(value: 90, unit: .milliliters)
      let (timeline, id) = try await corrected(
        [start, stop], partner: .pumpAmount(stopID: stop.id, amount: amount),
        to: [.pump(end: began + 540, amount: nil, duration: 540)])
      #expect(
        timeline.entries.first { $0.id == id }?.value
          == .pump(end: began + 540, amount: amount, duration: 540))
    }

    @Test func partnersStopStillEndsTheFeed() async throws {
      let start = CareEvent(date: began, kind: .nursingStart(side: .left), by: mine)
      let (timeline, id) = try await corrected(
        [start], partner: .nursingStop(startID: start.id),
        to: [.nursing(start: began - 60, end: nil, side: .left)])
      #expect(timeline.session(id)?.end == began + 300)
      #expect(timeline.session(id)?.start == began - 60)
    }

    @Test func partnersDeletionStays() async throws {
      let value = Entry.bottle(date: began, amount: Volume(value: 90, unit: .milliliters))
      let bottle = CareEvent(
        date: began, kind: .bottle(amount: Volume(value: 90, unit: .milliliters)), by: mine)
      // Edited there and back: the last value is the one the partner deleted.
      let (timeline, _) = try await corrected(
        [bottle],
        partner: .correction(entryID: bottle.id, replacement: nil, observed: [bottle.id]),
        to: [.bottle(date: began, amount: Volume(value: 120, unit: .milliliters)), value])
      #expect(timeline.entries.isEmpty)
    }
  }
#endif
