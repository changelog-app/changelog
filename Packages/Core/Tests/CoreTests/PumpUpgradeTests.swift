import Foundation
import Testing

@testable import Core

/// What an update does with a pump that an older version still timed.
struct PumpUpgradeTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let mine = UUID()

  private func pumpStart(_ minutes: Double) -> CareEvent {
    CareEvent(date: now - minutes * 60, kind: .pumpStart, by: mine)
  }

  private func point(_ date: Date) -> Entry { .pump(end: date, amount: nil, duration: nil) }

  @Test func aRunningPumpFinishesOnceAtItsStart() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { [now] in now })
      let pump = pumpStart(40)
      let nursing = CareEvent(date: now - 1200, kind: .nursingStart(side: .left), by: mine)
      try await journal.appendUnchecked(pump)
      try await journal.append(nursing)
      let original = try Data(contentsOf: url)

      try await journal.finishOpenPumps()
      let bytes = try Data(contentsOf: url)
      #expect(bytes.starts(with: original))
      let events = try await journal.load()
      #expect(events.count == 3 && events.last?.by == mine)
      let timeline = Timeline(events: events, now: now)
      #expect(timeline.openSessions.map(\.id) == [nursing.id])
      #expect(timeline.entries.first { $0.id == pump.id }?.value == point(pump.date))

      let relaunched = Journal(url: url, now: { [now] in now })
      for journal in [journal, relaunched] { try await journal.finishOpenPumps() }
      #expect(try Data(contentsOf: url) == bytes)

      let amount = Volume(value: 90, unit: .milliliters)
      let target = try #require(timeline.pumpAmountTarget(for: pump.id))
      try await relaunched.append(
        CareEvent(date: now, kind: .pumpAmount(stopID: target, amount: amount)))
      #expect(try await Summary(events: relaunched.load()).lastPumpAmount == amount)
    }
  }

  @Test func editedDeletedAndRepeatedPumpsKeepWhatWasShown() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { [now] in now })
      let (edited, deleted, second) = (pumpStart(50), pumpStart(40), pumpStart(30))
      let shown = now - 45 * 60
      try await journal.appendUnchecked(
        edited, deleted, second,
        CareEvent(
          date: now,
          kind: .correction(
            entryID: edited.id, replacement: .pumping(start: shown), observed: [edited.id])),
        CareEvent(
          date: now,
          kind: .correction(entryID: deleted.id, replacement: nil, observed: [deleted.id])))
      try await journal.finishOpenPumps()
      let entries = try await Timeline(events: journal.load(), now: now).entries
      #expect(entries.map(\.id) == [second.id, edited.id])
      #expect(entries.map(\.value) == [point(second.date), point(shown)])
    }
  }

  @Test func finishedOldPumpsAreLeftAlone() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { [now] in now })
      let pump = pumpStart(40)
      let stop = CareEvent(date: now - 1200, kind: .pumpStop(startID: pump.id), by: mine)
      let amount = Volume(value: 80, unit: .milliliters)
      try await journal.appendUnchecked(
        pump, stop,
        CareEvent(date: now - 600, kind: .pumpAmount(stopID: stop.id, amount: amount)))
      let bytes = try Data(contentsOf: url)
      try await journal.finishOpenPumps()
      #expect(try Data(contentsOf: url) == bytes)
      let entry = try #require(try await Timeline(events: journal.load()).entries.first)
      #expect(entry.value == .pump(end: stop.date, amount: amount, duration: 1200))

      let more = Entry.pump(
        end: stop.date, amount: Volume(value: 95, unit: .milliliters), duration: 1200)
      for replacement in [more, nil] {
        let seen = try await Timeline.observedIDs(for: pump.id, in: journal.load())
        try await journal.append(
          CareEvent(
            date: now,
            kind: .correction(entryID: pump.id, replacement: replacement, observed: seen)))
        #expect(
          try await Timeline(events: journal.load()).entries.first?.value == replacement)
      }
    }
  }

  /// The correction names the start and every edit, 39 bytes each. An entry without an author has room for one more.
  @Test(arguments: [0, 96, 97, 98, 200], [true, false])
  func aLongEditHistoryStillFits(edits: Int, author: Bool) async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { [now] in now })
      let most = author ? 96 : 97
      let pump = CareEvent(date: now - 2400, kind: .pumpStart, by: author ? mine : nil)
      try await journal.appendUnchecked(pump)
      var history = try Data(contentsOf: url)
      for _ in 0..<edits {
        let edit = CareEvent(
          date: now,
          kind: .correction(
            entryID: pump.id, replacement: .pumping(start: pump.date), observed: [pump.id]))
        history += try Journal.line(for: edit.stamped(.init(wall: 1, counter: 0))) + Data([0x0A])
      }
      try history.write(to: url)
      try await journal.finishOpenPumps()
      let events = try await journal.load()
      #expect(events.count == edits + 2)
      #expect(Timeline(events: events, now: now).openSessions.isEmpty)
      let entry = try #require(Timeline(events: events, now: now).entries.first)
      guard case .pump(let end, nil, let duration) = entry.value else {
        Issue.record("Not a finished pump")
        return
      }
      #expect(end == pump.date && (duration ?? 0) == 0)
      let finish = try #require(events.last)
      let size = try Journal.line(for: finish).count
      if case .correction = finish.kind {
        #expect(edits <= most)
        // The longest one leaves no room for another ID: the clock's reserve forces no early stop.
        #expect((size + 39 > Journal.maximumLineBytes) == (edits == most))
      } else {
        #expect(edits > most)
      }
    }
  }

  /// The journal's own checks wait for a correction stamped over 24 h ahead. The app shows it at once.
  @Test func aDateSetBackKeepsASavedAmount() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { [now] in now })
      let pump = pumpStart(40)
      try await journal.appendUnchecked(pump)
      try await journal.finishOpenPumps()
      let amount = Volume(value: 90, unit: .milliliters)
      try await journal.append(
        CareEvent(date: now, kind: .pumpAmount(stopID: pump.id, amount: amount)))
      let bytes = try Data(contentsOf: url)
      try await Journal(url: url, now: { [now] in now - 2 * 86_400 }).finishOpenPumps()
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func aClockOnceFarAheadBlocksNothing() async throws {
    try await withJournalFile { url in
      let pump = pumpStart(40)
      try await Journal(url: url, now: { [now] in now + 30 * 86_400 }).appendUnchecked(pump)
      let journal = Journal(url: url, now: { [now] in now })
      try await journal.finishOpenPumps()
      try await journal.append(CareEvent(date: now, kind: .pump(amount: nil, duration: 600)))
      let edited = Entry.pump(
        end: now - 1200, amount: Volume(value: 90, unit: .milliliters), duration: 1200)
      let seen = try await Timeline.observedIDs(for: pump.id, in: journal.load())
      try await journal.append(
        CareEvent(
          date: now, kind: .correction(entryID: pump.id, replacement: edited, observed: seen)))
      let bytes = try Data(contentsOf: url)
      try await Journal(url: url, now: { [now] in now }).finishOpenPumps()
      #expect(try Data(contentsOf: url) == bytes)
      let entries = try await Timeline(events: journal.load()).entries
      #expect(entries.first { $0.id == pump.id }?.value == edited)
    }
  }

  @Test func aRestoredBackupBringsNoRunningPump() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { [now] in now })
      let pump = pumpStart(40)
      let diaper = CareEvent(date: now - 60, kind: .diaper(.wet))
      try await journal.append(diaper)
      try await journal.finishOpenPumps()
      #expect(try await journal.restore([pump]) == 1)
      let restored = try await Timeline(events: journal.load(), now: now)
      #expect(restored.openSessions.isEmpty)
      #expect(restored.entries.first { $0.id == pump.id }?.value == point(pump.date))
      let bytes = try Data(contentsOf: url)
      #expect(try await journal.restore([pump]) == 0)
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  /// A phone on an older version reads the same two lines.
  @Test(arguments: [false, true])
  func anotherPhoneSeesItFinishedInAnyOrder(startLast: Bool) async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { [now] in now })
      let pump = pumpStart(40)
      try await journal.appendUnchecked(pump)
      try await journal.finishOpenPumps()
      let lines = try await journal.load().map {
        try #require(String(bytes: Journal.line(for: $0), encoding: .utf8))
      }
      try await withJournalFile { file in
        let other = Journal(url: file, now: { [now] in now })
        for line in startLast ? lines.reversed() : lines {
          #expect(try await other.merge([line]).appended == 1)
        }
        let timeline = try await Timeline(events: other.load(), now: now)
        #expect(timeline.entries.map(\.value) == [point(pump.date)])
        #expect(timeline.openSessions.isEmpty)
      }
    }
  }

  /// A practice log can hold a partner's running pump. It isn't ours to finish, and restore refuses the log.
  @Test func aPracticeJournalIsLeftAlone() async throws {
    try await withJournalFile { url in
      let journal = Journal(practiceURL: url, readBack: nil)
      try await journal.appendUnchecked(pumpStart(40))
      let bytes = try Data(contentsOf: url)
      try await journal.finishOpenPumps()
      #expect(try Data(contentsOf: url) == bytes)
      await #expect(throws: JournalError.invalidLocation) {
        try await journal.restore([CareEvent(date: now, kind: .diaper(.wet))])
      }
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func aMissingFileIsNotCreated() async throws {
    try await withJournalFile { url in
      try await Journal(url: url).finishOpenPumps()
      #expect(!FileManager.default.fileExists(atPath: url.path))
    }
  }
}
