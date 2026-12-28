import Foundation
import Testing

@testable import Core

/// `fixtures/sync/*.json` at the repository root: language-neutral §3.3 cases.
private struct SyncFixture {
  struct Invalid: Error { let file: String }

  let file: String
  let events: [CareEvent]
  let timeline: [TimelineEntry]
  let openSessions: [UUID]
  let held: Int
  let clamped: Set<UUID>
  let endedBy: [UUID: UUID?]

  static let directory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("fixtures/sync", isDirectory: true)

  static func all() throws -> [SyncFixture] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path)
      .filter { $0.hasSuffix(".json") }.sorted()
      .map { try load(directory.appendingPathComponent($0)) }
  }

  private static func load(_ url: URL) throws -> SyncFixture {
    let invalid = Invalid(file: url.lastPathComponent)
    func data(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    func ids(_ value: Any?) throws -> [UUID] {
      let parsed = (value as? [String])?.compactMap(UUID.init(uuidString:))
      guard let parsed, parsed.count == (value as? [String])?.count else { throw invalid }
      return parsed
    }
    guard
      let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
      let events = root["events"] as? [Any], let expect = root["expect"] as? [String: Any],
      let timeline = expect["timeline"] as? [[String: Any]], let held = expect["held"] as? Int,
      let endedBy = expect["endedBy"] as? [String: Any]
    else { throw invalid }
    let decoder = JSONDecoder()
    return try SyncFixture(
      file: url.lastPathComponent,
      events: events.map { try decoder.decode(CareEvent.self, from: data($0)) },
      timeline: timeline.map { row in
        guard let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)),
          let entry = row["entry"]
        else { throw invalid }
        return TimelineEntry(
          id: id, value: try decoder.decode(WireEntry.self, from: data(entry)).value)
      },
      openSessions: ids(expect["openSessions"]), held: held, clamped: Set(ids(expect["clamped"])),
      endedBy: Dictionary(
        uniqueKeysWithValues: try endedBy.map { key, value in
          guard let id = UUID(uuidString: key) else { throw invalid }
          return (id, (value as? String).flatMap(UUID.init(uuidString:)))
        }))
  }
}

/// Deterministic shuffles for fixtures too long to permute fully.
private struct SplitMix64: RandomNumberGenerator {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}

private func orders<T>(_ items: [T]) -> [[T]] {
  guard items.count <= 7 else {
    var random = SplitMix64(state: 279)
    return (0..<500).map { _ in items.shuffled(using: &random) }
  }
  guard let first = items.first else { return [[]] }
  return orders(Array(items.dropFirst())).flatMap { rest in
    (0...rest.count).map { index in
      var order = rest
      order.insert(first, at: index)
      return order
    }
  }
}

private struct Projection: Equatable {
  let entries: [TimelineEntry]
  let sessions: [Timeline.Session]
  let open: [Timeline.Session]
  let held: Int
  let summary: Summary

  init(_ events: [CareEvent]) {
    let timeline = Timeline(events: events)
    entries = timeline.entries
    sessions = timeline.entries.compactMap { timeline.session($0.id) }
    open = timeline.openSessions
    held = timeline.heldCount
    summary = Summary(timeline: timeline)
  }
}

struct SyncFixtureTests {
  @Test func seededRestoreMatchesUnionOfTwoPhones() async throws {
    var random = SplitMix64(state: 653)
    let now = Date(timeIntervalSince1970: 1_767_700_000)
    for fixture in try SyncFixture.all() {
      let date = now - Double(1 + random.next() % 86_400)
      let nursing = CareEvent(date: date, kind: .nursingStart(side: .left))
      let localOnly = CareEvent(date: date, kind: .nursingStart(side: .right))
      let root = CareEvent(date: date, kind: .diaper(.wet))
      let deletion = CareEvent(
        date: date, kind: .correction(entryID: root.id, replacement: nil, observed: [root.id]))
      let edit = CareEvent(
        date: date,
        kind: .correction(
          entryID: root.id, replacement: .diaper(date: date, kind: .dirty), observed: [root.id]),
        hlc: .init(wall: 1_768_000_000_000, counter: 0))
      let shared = (fixture.events + [root]).shuffled(using: &random)
      let left = shared + [deletion, nursing]
      let right = Array(shared.reversed()) + [localOnly, edit]
      let union = left + [localOnly, edit]
      try await withJournalFile { source in
        let first = Journal(url: source)
        try await self.merge(left, into: first)
        let backup = try Backup(
          events: await first.eventsForBackup(), volumeUnit: .milliliters, growthUnits: .metric)
        let decoded = try Backup.decode(backup.encoded()).events
        for populated in [false, true] {
          try await withJournalFile { destination in
            let second = Journal(url: destination)
            if populated { try await self.merge(right, into: second) }
            let expected = populated ? union : left
            #expect(try await second.restore(decoded) == (populated ? 2 : left.count))
            let actual = try await second.load()
            let actualByID = Dictionary(uniqueKeysWithValues: actual.map { ($0.id, $0) })
            let added = self.finishedPumps(in: actual, beyond: expected)
            #expect(actual.count == expected.count + added.count)
            #expect(
              expected.allSatisfy { event in
                actualByID[event.id].map { CareEvent.sameRecord(event, $0) } == true
              })
            #expect(Projection(actual) == Projection(expected + added))
            #expect(
              Timeline(events: actual, now: now).entries
                == Timeline(events: expected + added, now: now).entries)
            #expect(try await second.restore(decoded) == 0)
          }
        }
      }
    }
  }

  /// The only thing a restore adds: a pump that still ran ends at its start.
  private func finishedPumps(
    in actual: [CareEvent], beyond expected: [CareEvent]
  ) -> [CareEvent] {
    let known = Set(expected.map(\.id))
    let merged = actual.filter { known.contains($0.id) }
    let added = actual.filter { !known.contains($0.id) }
    let pumps = Timeline(events: expected).openSessions.filter { $0.kind == .pumping }
    let corrections = pumps.map { pump in
      CareEvent.Kind.correction(
        entryID: pump.id, replacement: .pump(end: pump.start, amount: nil, duration: nil),
        observed: Timeline.observedIDs(for: pump.id, in: merged))
    }
    #expect(added.map(\.kind) == corrections)
    #expect(added.map(\.by) == pumps.map(\.by))
    return added
  }

  private func merge(_ events: [CareEvent], into journal: Journal) async throws {
    let lines = try events.map {
      try #require(String(bytes: Journal.line(for: $0), encoding: .utf8))
    }
    #expect(try await journal.merge(lines).appended == events.count)
  }

  @Test func everyFixtureMatchesItsExpectationInEveryArrivalOrder() throws {
    let fixtures = try SyncFixture.all()
    #expect(fixtures.count >= 16)
    for fixture in fixtures {
      let file = Comment(rawValue: fixture.file)
      let expected = Projection(fixture.events)
      #expect(expected.entries.map(\.id) == fixture.timeline.map(\.id), file)
      #expect(expected.entries.map(\.value) == fixture.timeline.map(\.value), file)
      #expect(expected.open.map(\.id) == fixture.openSessions, file)
      #expect(expected.held == fixture.held, file)
      #expect(Set(expected.sessions.filter(\.clamped).map(\.id)) == fixture.clamped, file)
      for (id, author) in fixture.endedBy {
        #expect(expected.sessions.first { $0.id == id }?.endedBy == author, file)
      }
      let differing = orders(fixture.events).first { Projection($0) != expected }
      #expect(differing == nil, file)
    }
  }

  @Test func workedExampleEndsAtPartnersStop() throws {
    let fixture = try #require(
      try SyncFixture.all().first { $0.file == "offline-edit-keeps-partner-stop.json" })
    let timeline = Timeline(events: fixture.events)
    #expect(timeline.openSessions.isEmpty)
    let session = try #require(timeline.session(fixture.events[0].id))
    let partnerStop = fixture.events[1]
    let laterStop = fixture.events[2]
    #expect(session.end == partnerStop.date)
    #expect(session.endedBy == partnerStop.by)
    #expect(session.end != laterStop.date)
    #expect(session.start < fixture.events[0].date)
  }

  @Test func heldCorrectionAppliesOnceItsTargetArrives() {
    let diaper = CareEvent(date: Date(timeIntervalSince1970: 60), kind: .diaper(.wet))
    let edit = CareEvent(
      kind: .correction(
        entryID: diaper.id, replacement: .diaper(date: diaper.date, kind: .dirty),
        observed: [diaper.id]))
    let early = Timeline(events: [edit])
    #expect(early.entries.isEmpty && early.heldCount == 1)
    for events in orders([edit, diaper]) {
      let timeline = Timeline(events: events)
      #expect(timeline.heldCount == 0)
      #expect(timeline.entries.map(\.value) == [.diaper(date: diaper.date, kind: .dirty)])
    }
  }

  @Test func manyDeleteAndUndoRoundsProjectInOnePassEach() {
    let diaper = CareEvent(date: Date(timeIntervalSince1970: 60), kind: .diaper(.wet))
    var events = [diaper]
    for round in 0..<60 {
      let value: Entry? = round.isMultiple(of: 2) ? nil : .diaper(date: diaper.date, kind: .wet)
      let observed = Timeline.observedIDs(for: diaper.id, in: events)
      events.append(
        CareEvent(kind: .correction(entryID: diaper.id, replacement: value, observed: observed)))
    }
    #expect(Timeline(events: events).entries.map(\.id) == [diaper.id])
    #expect(Timeline(events: events.dropLast()).entries.isEmpty)
  }

  @Test func quarantinedCorrectionWinsOnlyOnceLocalTimeReachesIt() {
    let now = Date(timeIntervalSince1970: 1_767_582_000)
    let wallMs: Int64 = 1_767_582_000_000
    let bottle = CareEvent(date: now, kind: .bottle(amount: nil))
    func edit(_ milliliters: Double, wall: Int64) -> CareEvent {
      let amount = Volume(value: milliliters, unit: .milliliters)
      return CareEvent(
        date: now,
        kind: .correction(
          entryID: bottle.id, replacement: .bottle(date: now, amount: amount), observed: [bottle.id]
        ),
        hlc: .init(wall: wall, counter: 0))
    }
    let local = edit(60, wall: wallMs)
    let skewed = edit(90, wall: wallMs + 25 * 3_600_000)
    func amount(_ timeline: Timeline) -> Double? {
      guard case .bottle(_, let amount?, _) = timeline.entries.first?.value else { return nil }
      return amount.value
    }
    #expect(amount(Timeline(events: [bottle, local, skewed], now: now)) == 60)
    #expect(amount(Timeline(events: [bottle, local, skewed], now: now + 26 * 3_600)) == 90)
    #expect(amount(Timeline(events: [bottle, local, skewed])) == 90)
  }

  @Test func newestOpenSessionOfEachKindFillsTodayAndPumpsNeverCountAsFeeds() {
    let start = Date(timeIntervalSince1970: 1_767_582_000)
    let older = CareEvent(date: start, kind: .nursingStart(side: .left))
    let newer = CareEvent(date: start + 60, kind: .nursingStart(side: .right))
    let pump = CareEvent(date: start + 120, kind: .pumpStart)
    let summary = Summary(events: [pump, older, newer])
    #expect(summary.openSessions.map(\.id) == [pump.id, newer.id, older.id])
    #expect(summary.openNursing == newer && summary.openSide == .right)
    #expect(
      WidgetSnapshot(summary: summary, generatedAt: start + 180).runningFeedStart == newer.date)

    let past = CareEvent(date: start + 30, kind: .pump(amount: nil, duration: 600))
    let pumps = Summary(events: [pump, past])
    #expect(pumps.nextFeedEstimate(intervalMinutes: 150) == .noFeed)
    #expect(pumps.lastFeedStart == nil && pumps.openNursing == nil)
    let snapshot = WidgetSnapshot(summary: pumps, generatedAt: start + 180)
    #expect(snapshot.runningFeedStart == nil && snapshot.lastFeedStart == nil)
  }
}

extension SyncFixtureTests {
  @Test func racingLocalStopsWriteOnceAndReportTheWinner() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let start = CareEvent(kind: .nursingStart(side: nil))
      try await journal.append(start)
      let stops = (0..<2).map { _ in CareEvent(kind: .nursingStop(startID: start.id)) }
      let outcomes = try await withThrowingTaskGroup(of: (UUID, AppendOutcome).self) { group in
        for stop in stops { group.addTask { (stop.id, try await journal.append(stop)) } }
        return try await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
      }
      let events = try await journal.load()
      let written = try #require(events.last)
      #expect(events.count == 2 && stops.contains(written))
      #expect(outcomes[written.id] == .saved)
      let loser = try #require(stops.first { $0.id != written.id })
      #expect(outcomes[loser.id] == .alreadyStopped(by: nil, at: written.date))
    }
  }

  @Test func deletedEntryReturnsOnlyThroughUndo() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let diaper = CareEvent(kind: .diaper(.wet))
      let original = Entry.diaper(date: diaper.date, kind: .wet)
      try await journal.append(diaper)
      func correction(_ value: Entry?) async throws -> CareEvent {
        let observed = try await Timeline.observedIDs(for: diaper.id, in: journal.load())
        return CareEvent(
          kind: .correction(entryID: diaper.id, replacement: value, observed: observed))
      }
      try await journal.append(correction(nil))
      for stale in [Entry.diaper(date: diaper.date, kind: .dirty), nil] {
        let edit = try await correction(stale)
        await #expect(throws: JournalError.invalidCorrection(.unknownEntry)) {
          try await journal.append(edit)
        }
      }
      #expect(try await Timeline(events: journal.load()).entries.isEmpty)
      try await journal.append(correction(original))
      #expect(try await Timeline(events: journal.load()).entries.map(\.value) == [original])
    }
  }
}
