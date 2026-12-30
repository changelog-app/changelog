import Foundation
import Testing

@testable import Core

struct JournalReplayCacheTests {
  private func bottle(_ minute: Int) -> CareEvent {
    CareEvent(
      date: Date(timeIntervalSince1970: 1_797_000_000 + Double(minute) * 60),
      kind: .bottle(amount: nil))
  }

  /// The cached answer and a fresh decode of the same file.
  private func expectFresh(_ journal: Journal, at url: URL) async throws {
    let bytes = try Data(contentsOf: url)
    let (cached, fresh) = try await journal.bothReplays(bytes)
    #expect(cached.events == fresh.events)
    #expect(cached.offset == fresh.offset)
    #expect(cached.skipped == fresh.skipped)
    #expect(cached.lines.map(\.bytes) == fresh.lines.map(\.bytes))
  }

  @Test func appendedLinesJoinTheKnownOnes() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let events = (0..<4).map(bottle)
      for event in events.prefix(2) { try await journal.append(event) }
      try await expectFresh(journal, at: url)
      // Another process, like the widget, writes to the same file.
      let other = Journal(url: url)
      for event in events.suffix(2) { try await other.append(event) }
      #expect(try await journal.load() == events)
      try await expectFresh(journal, at: url)
      await #expect(throws: JournalError.duplicateEvent) { try await journal.append(events[0]) }
      await #expect(throws: JournalError.duplicateEvent) { try await journal.append(events[3]) }
    }
  }

  @Test func tornTailIsNeverRemembered() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      try await journal.append(bottle(0))
      let whole = try Data(contentsOf: url)
      try await journal.append(bottle(1))
      let both = try Data(contentsOf: url)
      try both.dropLast(5).write(to: url)
      #expect(try await journal.load() == (try Journal.replay(whole)).events)
      try both.write(to: url)
      #expect(try await journal.load() == (try Journal.replay(both)).events)
      try await expectFresh(journal, at: url)
    }
  }

  @Test func changedOldBytesDecodeEverythingAgain() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      for minute in 0..<3 { try await journal.append(bottle(minute)) }
      let old = try Data(contentsOf: url)
      let otherURL = url.deletingLastPathComponent().appending(path: "other.jsonl")
      let other = Journal(url: otherURL)
      for minute in 5..<8 { try await other.append(bottle(minute)) }
      let replaced = try Data(contentsOf: otherURL)
      try replaced.write(to: url)
      #expect(try await journal.load() == (try Journal.replay(replaced)).events)

      // Same length, one byte differs: never served from memory.
      var broken = replaced
      broken[broken.startIndex] = UInt8(ascii: "x")
      try broken.write(to: url)
      await #expect(throws: JournalError.corrupted) { try await journal.load() }
      try old.write(to: url)
      #expect(try await journal.load() == (try Journal.replay(old)).events)
      try Data().write(to: url)
      #expect(try await journal.load().isEmpty)
    }
  }

  private func expectSameFold(_ cached: Timeline, _ events: [CareEvent], now: Date? = nil) {
    let fresh = Timeline(events: events, now: now)
    #expect(cached.entries == fresh.entries)
    #expect(cached.heldCount == fresh.heldCount)
    #expect(cached.openSessions == fresh.openSessions)
    for event in events {
      #expect(cached.correctionTarget(event.id)?.value == fresh.correctionTarget(event.id)?.value)
      #expect(cached.correctionTarget(event.id)?.hidden == fresh.correctionTarget(event.id)?.hidden)
      #expect(cached.undoReplacement(stopID: event.id) == fresh.undoReplacement(stopID: event.id))
      #expect(cached.pumpAmountTarget(for: event.id) == fresh.pumpAmountTarget(for: event.id))
      #expect(cached.nursingSwitches(for: event.id) == fresh.nursingSwitches(for: event.id))
    }
  }

  /// Every kind of event, one more at a time and in any order, also before what it belongs to.
  @Test func addedEventsFoldLikeTheWholeLog() async throws {
    let nursing = CareEvent(date: bottle(0).date, kind: .nursingStart(side: .left))
    let nursingStop = CareEvent(date: bottle(20).date, kind: .nursingStop(startID: nursing.id))
    let pump = CareEvent(date: bottle(1).date, kind: .pumpStart)
    let pumpStop = CareEvent(date: bottle(15).date, kind: .pumpStop(startID: pump.id))
    let fed = bottle(30)
    let removal = CareEvent(
      date: bottle(31).date,
      kind: .correction(entryID: fed.id, replacement: nil, observed: [fed.id]))
    let value = Entry.bottle(date: fed.date, amount: nil)
    let events = [
      nursing,
      CareEvent(date: bottle(9).date, kind: .nursingSwitch(startID: nursing.id, side: .right)),
      bottle(12), nursingStop, pump,
      CareEvent(date: bottle(21).date, kind: .stopUndone(stopID: nursingStop.id)), pumpStop,
      CareEvent(
        date: bottle(16).date,
        kind: .pumpAmount(stopID: pumpStop.id, amount: Volume(value: 90, unit: .milliliters))),
      fed, bottle(30), removal,
      CareEvent(
        date: bottle(32).date,
        kind: .correction(
          entryID: fed.id, replacement: value, observed: [fed.id, removal.id])),
      CareEvent(
        date: bottle(33).date,
        kind: .correction(
          entryID: nursing.id,
          replacement: .nursing(start: bottle(-300).date, end: bottle(-290).date, side: .left),
          observed: [nursing.id, nursingStop.id])),
    ]
    var generator = SystemRandomNumberGenerator()
    let orders =
      [events, events.reversed()] + (0..<30).map { _ in events.shuffled(using: &generator) }
    try await withJournalFile { url in
      for order in orders {
        let journal = Journal(url: url)
        for count in 0...order.count {
          let known = Array(order.prefix(count))
          expectSameFold(await journal.timeline(of: known), known)
        }
        // Another log, or one that lost lines, never reuses the old fold.
        let other = Array(order.dropFirst(2))
        expectSameFold(await journal.timeline(of: other), other)
        expectSameFold(await journal.timeline(of: order + [order[0]]), order + [order[0]])
      }
    }
  }

  @Test func quarantinedCorrectionStillWaitsForItsTime() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let entry = bottle(0)
      let early = try #require(CareEvent.milliseconds(entry.date))
      let edit = CareEvent(
        date: entry.date,
        kind: .correction(
          entryID: entry.id, replacement: .bottle(date: bottle(5).date, amount: nil),
          observed: [entry.id]),
        hlc: CareEvent.HLC(wall: early + 3 * 86_400_000, counter: 0))
      let events = [entry, edit]
      _ = await journal.timeline(of: events)
      for days in [0, 4] {
        let now = entry.date + Double(days) * 86_400
        expectSameFold(await journal.timeline(of: events, now: now), events, now: now)
      }
    }
  }

  @Test func everyEntryFindsTheSameEventsInTheIndex() async throws {
    let nursing = CareEvent(date: bottle(0).date, kind: .nursingStart(side: .left))
    let nursingStop = CareEvent(date: bottle(20).date, kind: .nursingStop(startID: nursing.id))
    let pump = CareEvent(date: bottle(1).date, kind: .pumpStart)
    let pumpStop = CareEvent(date: bottle(15).date, kind: .pumpStop(startID: pump.id))
    let amount = Volume(value: 90, unit: .milliliters)
    let events = [
      nursing,
      CareEvent(date: bottle(9).date, kind: .nursingSwitch(startID: nursing.id, side: .right)),
      nursingStop, CareEvent(date: bottle(21).date, kind: .stopUndone(stopID: nursingStop.id)),
      pump, pumpStop,
      CareEvent(date: bottle(16).date, kind: .pumpAmount(stopID: pumpStop.id, amount: amount)),
      bottle(30),
      CareEvent(
        date: bottle(31).date,
        kind: .correction(entryID: nursing.id, replacement: nil, observed: [nursing.id])),
    ]
    let index = Timeline.observedIDs(in: events)
    for id in [nursing.id, pump.id, events[7].id] {
      #expect(index[id] == Timeline.observedIDs(for: id, in: events))
    }
  }
}

extension Journal {
  fileprivate func bothReplays(_ bytes: Data) throws -> (cached: Replay, fresh: Replay) {
    (try replayed(bytes), try Self.replay(bytes))
  }
}
