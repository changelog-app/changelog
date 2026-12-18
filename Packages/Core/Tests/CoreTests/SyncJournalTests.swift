import Foundation
import Testing

@testable import Core

private let now = Date(timeIntervalSince1970: 1_767_583_560)
private let nowMs: Int64 = 1_767_583_560_000
private let day: Int64 = 24 * 60 * 60 * 1000

private func id(_ number: Int) -> String {
  let digits = String(number)
  return "aaaaaaaa-0000-4000-8000-" + String(repeating: "0", count: 12 - digits.count) + digits
}
private func uuid(_ number: Int) -> UUID { UUID(uuidString: id(number))! }

private func remote(_ number: Int, _ fields: String, hlc: String = "[\(nowMs),0]") -> String {
  #"{"v":2,"id":"\#(id(number))","at":\#(nowMs),"by":"cccccccc-0000-4000-8000-000000000009","hlc":\#(hlc),\#(fields)}"#
}

private func write(_ text: String, to url: URL) throws {
  try Data(text.utf8).write(to: url)
}

private func names(beside url: URL) throws -> [String] {
  try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).sorted()
}

// Another phone's line (noncanonical spacing, nonzero counter) and an unknown type: kept verbatim.
private let remoteLine = """
  {"v":2, "id":"aaaaaaaa-0000-4000-8000-000000000005","type":"diaper","diaper":"wet",\
  "at":978307228000,"by":"cccccccc-0000-4000-8000-000000000009","hlc":[978307228000,3]}
  """
private let unknownLine = """
  {"v":2,"id":"aaaaaaaa-0000-4000-8000-000000000006","type":"futureKind","at":978307229000,\
  "by":null,"hlc":[978307229000,0]}
  """

// v1 lines from the pre-v2 encoder (reference-date seconds), one pair line, two v2 lines, torn tail.
private let legacyHistory =
  [
    #"{"date":25.125,"id":"AAAAAAAA-0000-4000-8000-000000000001","kind":{"nursingStart":{"side":"left"}}}"#,
    #"{"date":26.5,"id":"AAAAAAAA-0000-4000-8000-000000000002","kind":{"pumpStart":{}}}"#,
    remoteLine,
    unknownLine,
    """
    {"date":30.0004,"nursingStartID":"AAAAAAAA-0000-4000-8000-000000000001",\
    "nursingStopID":"AAAAAAAA-0000-4000-8000-000000000003",\
    "pumpStartID":"AAAAAAAA-0000-4000-8000-000000000002",\
    "pumpStopID":"AAAAAAAA-0000-4000-8000-000000000004"}
    """,
    """
    {"date":40,"id":"AAAAAAAA-0000-4000-8000-000000000007",\
    "kind":{"correction":{"entryID":"AAAAAAAA-0000-4000-8000-000000000005"}}}
    """,
  ].joined(separator: "\n") + "\n" + #"{"id":"#

private let upgradedHistory =
  [
    """
    {"at":978307225125,"by":null,"hlc":[978307225125,0],"id":"\(id(1))",\
    "side":"left","type":"nursingStart","v":2}
    """,
    #"{"at":978307226500,"by":null,"hlc":[978307226500,0],"id":"\#(id(2))","type":"pumpStart","v":2}"#,
    remoteLine,
    unknownLine,
    """
    {"at":978307230000,"by":null,"hlc":[978307230000,0],"id":"\(id(3))",\
    "start":"\(id(1))","type":"nursingStop","v":2}
    """,
    """
    {"at":978307230000,"by":null,"hlc":[978307230000,0],"id":"\(id(4))",\
    "start":"\(id(2))","type":"pumpStop","v":2}
    """,
    """
    {"at":978307240000,"by":null,"entry":"\(id(5))","hlc":[978307240000,0],"id":"\(id(7))",\
    "observed":[],"replacement":null,"type":"correction","v":2}
    """,
  ].joined(separator: "\n") + "\n"

struct SyncJournalTests {
  @Test func upgradeIsGoldenDeterministicAndRunsOnce() async throws {
    var outputs: [Data] = []
    for _ in 0..<2 {
      try await withJournalFile { url in
        let journal = Journal(url: url, now: { now })
        _ = try await journal.load()
        try write(legacyHistory, to: url)
        #expect(try await journal.upgradeToV2())
        let upgraded = try Data(contentsOf: url)
        #expect(upgraded == Data(upgradedHistory.utf8))
        #expect(try await !journal.upgradeToV2())
        #expect(try Data(contentsOf: url) == upgraded)
        #expect(try await journal.load().map(\.id) == [1, 2, 5, 3, 4, 7].map(uuid))
        #expect(try await journal.skippedLineCount() == 1)
        let copy = url.deletingLastPathComponent().appendingPathComponent("v1-history-\(nowMs)")
        #expect(try Data(contentsOf: copy) == Data(legacyHistory.utf8))
        outputs.append(upgraded)
      }
    }
    #expect(outputs[0] == outputs[1])
  }

  @Test func oldHistoryCopyLastsOneWeek() async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      _ = try await Journal(url: url).load()
      try write(legacyHistory, to: url)
      try await Journal(url: url, now: { now }).upgradeToV2()
      for name in ["v1-history-x", "v1-history-\(nowMs + 15 * day)", "v1-history-\(Int64.min)"] {
        try Data("stale".utf8).write(to: directory.appendingPathComponent(name))
      }
      let copy = "v1-history-\(nowMs)"
      let lastDay = Date(timeIntervalSince1970: now.timeIntervalSince1970 + 7 * 86_400 - 0.001)
      _ = try await Journal(url: url, now: { lastDay }).load()
      #expect(try names(beside: url) == ["events.jsonl", copy])
      let week = Date(timeIntervalSince1970: now.timeIntervalSince1970 + 7 * 86_400)
      _ = try await Journal(url: url, now: { week }).load()
      #expect(try names(beside: url) == ["events.jsonl"])
      #expect(try Data(contentsOf: url) == Data(upgradedHistory.utf8))
    }
  }

  @Test(arguments: StagedWrite.Stage.allCases)
  func failedUpgradeStageLeavesOldHistory(stage: StagedWrite.Stage) async throws {
    try await withJournalFile { url in
      let failing = StagedWrite { if $0 == stage { throw StagedWriteFailure() } }
      let journal = Journal(url: url, now: { now }, staged: failing)
      _ = try await journal.load()
      try write(legacyHistory, to: url)
      await #expect(throws: StagedWriteFailure.self) { try await journal.upgradeToV2() }
      #expect(try Data(contentsOf: url) == Data(legacyHistory.utf8))
      #expect(try names(beside: url) == ["events.jsonl"])
    }
  }

  @Test func corruptMiddleLineBlocksUpgradeAndCrashTempsAreRemoved() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { now })
      _ = try await journal.load()
      let lines = legacyHistory.split(separator: "\n")
      let corrupt = Data("\(lines[0])\nbad\n\(lines[1])\n".utf8)
      try corrupt.write(to: url)
      await #expect(throws: JournalError.corrupted) { try await journal.upgradeToV2() }
      #expect(try Data(contentsOf: url) == corrupt)

      try write(legacyHistory, to: url)
      let temp = url.deletingLastPathComponent().appendingPathComponent(".staged-crashed")
      try Data(upgradedHistory.prefix(40).utf8).write(to: temp)
      #expect(try await journal.skippedLineCount() == 1)
      #expect(try names(beside: url) == ["events.jsonl"])
      #expect(try Data(contentsOf: url) == Data(legacyHistory.utf8))
    }
  }

  @Test func upgradeIsExclusiveWithAppends() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { now })
      _ = try await journal.load()
      try write(legacyHistory, to: url)
      let notes = (0..<6).map { CareEvent(date: now, kind: .note("Synthetic \($0)")) }
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { try await journal.upgradeToV2() }
        for note in notes { group.addTask { try await journal.append(note) } }
        try await group.waitForAll()
      }
      #expect(try await !journal.upgradeToV2())
      let ids = try await journal.load().map(\.id)
      #expect(Array(ids.prefix(6)) == [1, 2, 5, 3, 4, 7].map(uuid))
      #expect(Set(ids.dropFirst(6)) == Set(notes.map(\.id)))
    }
  }
}

extension SyncJournalTests {
  @Test func legacyGrowthRedeliveryUsesExactCanonicalContentAndClock() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { now })
      func growth(_ unit: String, _ value: Double, clock: Int = 0) -> String {
        remote(
          1, #""type":"growth","measurement":{"weight":{"unit":"\#(unit)","value":\#(value)}}"#,
          hlc: "[\(nowMs),\(clock)]")
      }
      let canonical = growth("grams", 4200)
      let legacy = growth("kilograms", 4.2)
      #expect(try await journal.merge([legacy]) == MergeResult(appended: 1))
      let stored = try String(contentsOf: url, encoding: .utf8)
      #expect(stored.contains(#""unit":"grams""#) && !stored.contains("kilograms"))
      let relaunched = Journal(url: url, now: { now })
      #expect(
        try await relaunched.merge([
          canonical, growth("grams", Double(4200).nextUp), growth("grams", 4200, clock: 1),
        ])
          == MergeResult(duplicates: 1, conflicts: 2))
      #expect(try String(contentsOf: url, encoding: .utf8) == stored)
      let files = try names(beside: url)
      #expect(!files.contains { $0.hasPrefix(Journal.growthCopyPrefix) })
    }
  }

  @Test func mergeKeepsFirstCountsEveryLineAndIsIdempotent() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { now })
      let local = CareEvent(id: uuid(1), date: now, kind: .diaper(.wet))
      try await journal.append(local)
      let before = try Data(contentsOf: url)
      let opaque = remote(2, #""type":"futureKind","shape":{"a":1,"b":[true]}"#)
      let future = HLC(wall: nowMs + day + 1, counter: 0)
      let lines = [
        remote(3, #""type":"diaper","diaper":"dirty""#, hlc: "[\(nowMs + 60_000),4]"),
        opaque,
        #"{ "shape":{"b":[true],"a":1},"type":"futureKind","hlc":[\#(nowMs),0],"#
          + #""by":"cccccccc-0000-4000-8000-000000000009","at":\#(nowMs),"id":"\#(id(2))","v":2}"#,
        remote(1, #""type":"diaper","diaper":"mixed""#),
        remote(4, #""type":"pumpStart""#),
        remote(4, #""type":"pumpStart""#, hlc: "[\(nowMs),1]"),
        remote(5, #""type":"pumpStart""#, hlc: "[\(future.wall),0]"),
        remote(6, #""type":"note","text":"a\#nb""#), remote(6, #""type":"pumpStart""#) + "\r",
        remote(6, #""type":"note","text":"\#(String(repeating: "x", count: 4096))""#),
        remote(6, #""type":"pumpStart""#, hlc: "[-1,0]"),
        remote(6, #""type":"pumpStart""#, hlc: "[1,2,3]"),
        remote(6, #""type":"pumpStart""#, hlc: "[1.5,0]"),
        remote(6, #""type":"pumpStart""#, hlc: #""now""#),
        remote(6, #""type":"pumpStart","unused":[1,]"#),
        #"{"v":2,"id":"\#(id(6))","at":"soon","by":null,"hlc":[1,0],"type":"pumpStart"}"#,
        #"{"date":1,"id":"\#(id(6))","kind":{"pumpStart":{}}}"#,
        #"{"v":3,"id":"\#(id(6))","hlc":[1,0]}"#,
        remote(6, #""type":"pumpStart""#).replacingOccurrences(of: id(6), with: id(6).uppercased()),
        "[1]", "bad",
      ]
      let expected = MergeResult(
        appended: 3, unknownKept: 1, duplicates: 1, conflicts: 2, rejected: 14)
      #expect(try await journal.merge(lines) == expected)
      let merged = try Data(contentsOf: url)
      let added = [lines[0], opaque, lines[4], lines[6]].joined(separator: "\n") + "\n"
      #expect(merged == before + Data(added.utf8))
      #expect(try await journal.load().first == local)
      #expect(try await journal.integrityConflictCount() == 2)

      let again = MergeResult(duplicates: 5, conflicts: 2, rejected: 14)
      #expect(try await journal.merge(lines) == again)
      #expect(try Data(contentsOf: url) == merged)
      #expect(try await journal.integrityConflictCount() == 2)

      // Each accepted line was received (w+60 s: c 5, 6, 7); the quarantined one was not.
      let next = CareEvent(date: now, kind: .diaper(.mixed))
      try await Journal(url: url, now: { now }).append(next)
      let stamped = try #require(try await journal.load().last)
      #expect(stamped == next)
      #expect(stamped.hlc == HLC(wall: nowMs + 60_000, counter: 8))
    }
  }

  @Test func conflictFreeMergeIsOrderIndependent() async throws {
    let lines = [
      remote(1, #""type":"pumpStart""#), remote(2, #""type":"futureKind""#),
      remote(3, #""type":"pumpStop","start":"\#(id(1))""#),
      remote(4, #""type":"nursingStop","start":"\#(id(9))""#),
    ]
    var results: [[CareEvent]] = []
    for order in [lines, lines.reversed()] {
      try await withJournalFile { url in
        let journal = Journal(url: url, now: { now })
        #expect(try await journal.merge(order) == MergeResult(appended: 3, unknownKept: 1))
        #expect(try await journal.skippedLineCount() == 1)
        results.append(try await journal.load().sorted { $0.id.uuidString < $1.id.uuidString })
      }
    }
    #expect(results[0] == results[1])
    #expect(results[0].map(\.hlc) == results[1].map(\.hlc))
  }

  @Test func localStampsNeverMoveBackAndSurviveFailedCheckpoint() async throws {
    try await withJournalFile { url in
      let failing = StagedWrite { if $0 == .swap { throw StagedWriteFailure() } }
      let journal = Journal(url: url, now: { now }, staged: failing)
      let first = CareEvent(date: now, kind: .diaper(.wet))
      try await journal.append(first)
      #expect(try names(beside: url) == ["events.jsonl"])
      await #expect(throws: JournalError.duplicateEvent) { try await journal.append(first) }
      #expect(try await journal.load(recovering: first) == [first])

      let earlier = Date(timeIntervalSince1970: now.timeIntervalSince1970 - 60)
      let relaunched = Journal(url: url, now: { earlier })
      try await relaunched.append(CareEvent(date: earlier, kind: .diaper(.dirty)))
      let pump = CareEvent(date: now, kind: .pumpStart)
      try await Journal(url: url, now: { now }).append(pump)
      let stop = try await relaunched.stopObserved(nursingID: nil, pumpID: pump.id, at: now)
      let stamps = try await relaunched.load().map(\.hlc)
      #expect(stamps == (0...3).map { HLC(wall: nowMs, counter: $0) })
      #expect(stop.map(\.hlc) == [stamps[3]])
    }
  }

  @Test func pendingIDsSurviveRelaunch() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url, now: { now })
      let events = [DiaperKind.wet, .dirty, .mixed].map { CareEvent(date: now, kind: .diaper($0)) }
      try await journal.append(events[0])
      #expect(try await journal.merge([remote(2, #""type":"futureKind""#)]).unknownKept == 1)
      for event in events.dropFirst() { try await journal.append(event) }
      #expect(
        try await journal.pendingIDs() == [events[0].id, uuid(2), events[1].id, events[2].id])
      try await journal.markConfirmed([events[1].id, uuid(2), uuid(99)])
      let failing = StagedWrite { _ in throw StagedWriteFailure() }
      await #expect(throws: StagedWriteFailure.self) {
        try await Journal(url: url, now: { now }, staged: failing).markConfirmed([events[0].id])
      }
      try await Journal(url: url, now: { now }, staged: failing).markConfirmed([uuid(2)])
      #expect(try await Journal(url: url).pendingIDs() == [events[0].id, events[2].id])
    }
  }
}
