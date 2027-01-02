import Foundation
import Testing

@testable import Core

@MainActor
struct CareShortcutsTests {
  static func withEnvironment(
    readBack: (@Sendable (URL, UInt64) throws -> Data)? = nil,
    publisher: SnapshotPublisher = .discarding,
    protectedDataAvailable: Bool = true,
    _ test: @MainActor (ShortcutEnvironment, URL) async throws -> Void
  ) async throws {
    let suite = UUID().uuidString
    let directory = FileManager.default.temporaryDirectory.appending(path: suite)
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
      try? FileManager.default.removeItem(at: directory)
      defaults.removePersistentDomain(forName: suite)
    }
    let url = directory.appending(path: "events.jsonl")
    let journal = readBack.map { Journal(url: url, readBack: $0) } ?? Journal(url: url)
    try await test(
      ShortcutEnvironment(
        journal: journal, defaults: defaults, publisher: publisher,
        modeStore: DemoModeStore(applicationSupport: directory, realJournal: journal),
        protectedDataAvailable: { protectedDataAvailable }),
      url)
  }

  @Test(arguments: VolumeUnit.allCases)
  func bottleUsesStoredUnit(unit: VolumeUnit) async throws {
    let probe = SnapshotProbe()
    try await Self.withEnvironment(publisher: probe.publisher()) { env, _ in
      env.defaults.set(unit.rawValue, forKey: "bottleVolumeUnit")
      var bottle = LogBottleIntent()
      bottle.amount = 2.5
      let reply = try await bottle.reply(env: env)
      #expect(reply == "Bottle saved.")
      let kinds = try await env.journal.load().map(\.kind)
      let amount = Volume(value: 2.5, unit: unit)
      #expect(kinds == [.bottle(amount: amount)])
      #expect(probe.snapshot?.lastFeed?.amount == amount.value(in: .milliliters))
      #expect(probe.calls.last == .reload)
    }
  }

  @Test func omittedAmountAppearsAfterQuickLogRefresh() async throws {
    try await Self.withEnvironment { env, _ in
      let existing = CareEvent(kind: .diaper(.wet))
      try await env.journal.append(existing)
      let store = QuickLogStore(journal: env.journal, publisher: .discarding)
      await store.refresh()
      #expect(store.summary?.lastBottle == nil)
      let reply = try await LogBottleIntent().reply(env: env)
      #expect(reply == "Bottle saved.")
      await store.refresh()
      #expect(store.summary?.lastBottle?.kind == .bottle(amount: nil))
      let events = try await env.journal.load()
      #expect(events.count == 2)
      #expect(events.first == existing)
    }
  }

  @Test(arguments: [0.0, -1.0, Double.infinity, Double.nan])
  func invalidBottleAmountDoesNotWrite(amount: Double) async throws {
    try await Self.withEnvironment { env, _ in
      var bottle = LogBottleIntent()
      bottle.amount = amount
      let error = await #expect(throws: CareIntentError.self) { try await bottle.reply(env: env) }
      #expect(error?.message == "Enter an amount greater than zero, or leave it blank.")
      let events = try await env.journal.load()
      #expect(events.isEmpty)
    }
  }

  @Test func runningFeedGuardsPreserveStartID() async throws {
    let probe = SnapshotProbe()
    try await Self.withEnvironment(publisher: probe.publisher()) { env, _ in
      let stop = StopNursingIntent()
      let none = await stop.reply(env: env)
      #expect(none == "Nursing isn't running.")
      var start = StartNursingIntent()
      start.side = .right
      let started = await start.reply(env: env)
      #expect(started == "Feed saved.")
      let beforeDuplicate = probe.calls
      #expect(beforeDuplicate.count == 2)
      #expect(beforeDuplicate.last == .reload)
      let duplicate = await StartNursingIntent().reply(env: env)
      #expect(duplicate.contains("already running"))
      #expect(probe.calls == beforeDuplicate)
      let running = try await env.journal.load()
      let first = try #require(running.first)
      #expect(running.map(\.kind) == [.nursingStart(side: .right)])
      let stopped = await stop.reply(env: env)
      #expect(stopped == "Nursing stopped. Under 1 minute.")
      let kinds = try await env.journal.load().map(\.kind)
      #expect(kinds == [first.kind, .nursingStop(startID: first.id)])
    }
  }

  @Test func staleStopLeavesReplacementFeedRunning() async throws {
    try await Self.withEnvironment { env, _ in
      let first = CareEvent(kind: .nursingStart(side: nil))
      try await env.journal.append(first)
      let staleStop = CareEvent(kind: .nursingStop(startID: first.id))
      _ = await StopNursingIntent().reply(env: env)
      _ = await StartNursingIntent().reply(env: env)
      let before = try await env.journal.load()
      let replacement = try #require(Summary(events: before).openNursing)
      #expect(replacement.id != first.id)
      let stopped = try #require(before.first { $0.kind == .nursingStop(startID: first.id) })
      let (result, log) = await CareLog.commit(
        staleStop, journal: env.journal, publisher: .discarding)
      #expect(log == nil)
      #expect(result == .alreadyStopped(by: nil, at: stopped.date))
      #expect(try await env.journal.load() == before)
    }
  }

  @Test func feedChangedReply() async throws {
    try await Self.withEnvironment { env, url in
      let start = CareEvent(kind: .nursingStart(side: .right))
      try await env.journal.append(start)
      let observed = try await NursingTimer(env: env)
      try await env.journal.append(CareEvent(kind: .nursingStop(startID: start.id)))
      let replacement = CareEvent(kind: .nursingStart(side: .left))
      try await env.journal.append(replacement)
      let before = try Data(contentsOf: url)
      let reply = await observed.stop(env: env, idle: "")
      #expect(reply == "The timer changed. Open Changelog to check.")
      #expect(try Data(contentsOf: url) == before)
      #expect(Summary(events: try await env.journal.load()).openNursing == replacement)
    }
  }

  @Test func readFailureReplies() async throws {
    try await Self.withEnvironment(protectedDataAvailable: false) { env, url in
      _ = try await env.journal.load()
      let invalid = Data("invalid\n".utf8)
      try invalid.write(to: url)
      let stopped = await StopNursingIntent().reply(env: env)
      let lastFeed = await LastFeedIntent().reply(env: env)
      #expect(stopped == "Couldn't save. Open Changelog to try again.")
      #expect(lastFeed == "Couldn't read the last feed. Open Changelog to check.")
      #expect(try Data(contentsOf: url) == invalid)
    }
  }

  @Test func logsMixedDiaper() async throws {
    try await Self.withEnvironment { env, _ in
      var diaper = LogDiaperIntent()
      diaper.kind = .mixed
      let reply = await diaper.reply(env: env)
      #expect(reply == "Mixed diaper saved.")
      let kinds = try await env.journal.load().map(\.kind)
      #expect(kinds == [.diaper(.mixed)])
    }
  }

  @Test func bottleRemembersJournalMilkWithoutAnAmount() async throws {
    try await Self.withEnvironment { env, _ in
      var first = LogBottleIntent()
      first.milk = .formula
      _ = try await first.reply(env: env)
      _ = try await LogBottleIntent().reply(env: env)
      let kinds = try await env.journal.load().map(\.kind)
      #expect(
        kinds == [.bottle(amount: nil, milk: .formula), .bottle(amount: nil, milk: .formula)])
    }
  }

  @Test func logAPastPumpUsesUnitWithoutChangingLastFeed() async throws {
    try await Self.withEnvironment { env, _ in
      env.defaults.set(VolumeUnit.fluidOunces.rawValue, forKey: "bottleVolumeUnit")
      let now = Date(timeIntervalSinceReferenceDate: 25_200)
      var past = LogPumpIntent()
      past.amount = 2.5
      past.minutes = 18
      past.ended = now.addingTimeInterval(-3600)
      #expect(await past.reply(env: env, now: now) == "Pump saved.")
      let events = try await env.journal.load()
      #expect(events.first?.date == past.ended)
      #expect(
        events.map(\.kind) == [
          .pump(amount: Volume(value: 2.5, unit: .fluidOunces), duration: 1080)
        ])
      #expect(await LastFeedIntent().reply(env: env) == "No feeds yet.")
    }
  }

  /// Minutes before now. A pump of 20 minutes, 10 hours ago, is the last one with a length.
  struct PumpRow: Sendable {
    var minutes: Int?
    var ended: Int?
    var started: Int?
    var knowsLength = true
    /// Stored end and seconds, or the refusal.
    var end: Int?
    var refusal: String?
  }

  private nonisolated static var overlap: String {
    let start = pumpNow.addingTimeInterval(-620 * 60)
    return "Overlaps the pump that started \(start.formatted(date: .omitted, time: .shortened))."
  }
  private nonisolated static let pumpNow = Date(timeIntervalSinceReferenceDate: 800_000_000)

  @Test(arguments: [
    PumpRow(end: 20), PumpRow(knowsLength: false, end: 15), PumpRow(ended: 30, end: 50),
    PumpRow(minutes: 18, end: 0), PumpRow(minutes: 18, ended: 60, end: 60),
    PumpRow(started: 30, end: 30), PumpRow(minutes: 10, started: 30, end: 20),
    PumpRow(ended: 5, started: 30, refusal: "Give either Started or Ended."),
    PumpRow(
      minutes: 31, started: 30,
      refusal: "A pump can't end in the future. Start earlier or shorten the duration."),
    PumpRow(ended: 1500, refusal: "Choose an end time in the past 24 hours."),
    PumpRow(started: 1500, refusal: "Choose a start time in the past 24 hours."),
    PumpRow(ended: 590, refusal: overlap), PumpRow(started: 610, refusal: overlap),
    PumpRow(minutes: 5, ended: 610, refusal: overlap),
  ])
  func pumpShortcutSavesOnlyWhatWasGiven(row: PumpRow) async throws {
    try await Self.withEnvironment { env, _ in
      let now = Self.pumpNow
      func ago(_ minutes: Int) -> Date { now - Double(minutes * 60) }
      if row.knowsLength {
        try await env.journal.appendUnchecked(
          CareEvent(date: ago(600), kind: .pump(amount: nil, duration: 1200)))
      }
      let before = try await env.journal.load().count
      var intent = LogPumpIntent()
      intent.minutes = row.minutes
      intent.ended = row.ended.map(ago)
      intent.started = row.started.map(ago)
      #expect(await intent.reply(env: env, now: now) == row.refusal ?? "Pump saved.")
      let added = try await env.journal.load().dropFirst(before)
      #expect(added.map(\.date) == row.end.map { [ago($0)] } ?? [])
      let kind = CareEvent.Kind.pump(amount: nil, duration: row.minutes.map { Double($0 * 60) })
      #expect(added.allSatisfy { $0.kind == kind })
    }
  }

  @Test func stopTimerStopsNursingWithoutAsking() async throws {
    try await Self.withEnvironment { env, _ in
      #expect(await StopTimerIntent().reply(env: env) == "Nothing is running.")
      _ = await StartNursingIntent().reply(env: env)
      #expect(await LogPumpIntent().reply(env: env) == "Pump saved.")
      #expect(await StopTimerIntent().reply(env: env) == "Nursing stopped. Under 1 minute.")
      let events = try await env.journal.load()
      try #require(events.count == 3)
      #expect(events[2].kind == .nursingStop(startID: events[0].id))
    }
  }

  @Test func failedPumpVerificationGetsNoSuccessReply() async throws {
    let mismatch: @Sendable (URL, UInt64) throws -> Data = { _, _ in Data() }
    try await Self.withEnvironment(readBack: mismatch) { env, _ in
      let text = await LogPumpIntent().reply(env: env)
      #expect(text == "Couldn't save. Open Changelog to try again.")
    }
  }

}

extension CareShortcutsTests {
  @Test func unverifiedBottleGetsFailureReplyEvenWhenBytesLanded() async throws {
    let mismatch: @Sendable (URL, UInt64) throws -> Data = { _, _ in Data() }
    try await Self.withEnvironment(readBack: mismatch) { env, _ in
      let error = await #expect(throws: CareIntentError.self) {
        try await LogBottleIntent().reply(env: env)
      }
      #expect(error?.message == "Couldn't save the bottle. Open Changelog to check.")
      let kinds = try await env.journal.load().map(\.kind)
      #expect(kinds == [.bottle(amount: nil)])
    }
  }

  @Test func onlyPermissionFailureWithProtectedDataUnavailableNeedsFirstUnlock() {
    let denied = CocoaError(.fileReadNoPermission)
    #expect(CareLog.needsFirstUnlock(denied, protectedDataAvailable: false))
    #expect(!CareLog.needsFirstUnlock(denied, protectedDataAvailable: true))
    let mismatch = JournalError.verificationFailed
    #expect(!CareLog.needsFirstUnlock(mismatch, protectedDataAvailable: false))
  }

  @Test func lastFeedDoesNotReadOutOriginalOrEditedNotes() async throws {
    try await Self.withEnvironment { env, _ in
      let note = CareEvent(kind: .note("Synthetic first note"))
      try await env.journal.append(note)
      let question = LastFeedIntent()
      #expect(await question.reply(env: env) == "No feeds yet.")
      let replacement = Entry.note(date: note.date, text: "Synthetic second note")
      try await env.journal.append(
        CareEvent(kind: .correction(entryID: note.id, replacement: replacement)))
      #expect(await question.reply(env: env) == "No feeds yet.")
    }
  }

  @Test func unverifiedDiaperReturnsFailureDialog() async throws {
    let mismatch: @Sendable (URL, UInt64) throws -> Data = { _, _ in Data() }
    try await Self.withEnvironment(readBack: mismatch) { env, _ in
      var diaper = LogDiaperIntent()
      diaper.kind = .wet
      let reply = await diaper.reply(env: env)
      #expect(reply == "Couldn't save the diaper. Open Changelog to check.")
    }
  }

  @Test(arguments: [false, true])
  func saveUnlockReply(protectedDataAvailable: Bool) async throws {
    let denied: @Sendable (URL, UInt64) throws -> Data = { _, _ in
      throw CocoaError(.fileReadNoPermission)
    }
    try await Self.withEnvironment(
      readBack: denied, protectedDataAvailable: protectedDataAvailable
    ) { env, _ in
      let error = await #expect(throws: CareIntentError.self) {
        try await LogBottleIntent().reply(env: env)
      }
      let expected =
        protectedDataAvailable
        ? "Couldn't save the bottle. Open Changelog to check."
        : "Unlock your iPhone once, then try again."
      #expect(error?.errorDescription == expected)
      if !protectedDataAvailable {
        #expect(await StartNursingIntent().reply(env: env) == expected)
      }
    }
  }

  enum FeedRead: CaseIterable {
    case stopNursing, lastFeed
  }

  @Test(arguments: FeedRead.allCases)
  func readUnlockReply(intent: FeedRead) async throws {
    try await Self.withEnvironment(protectedDataAvailable: false) { env, url in
      let start = CareEvent(kind: .nursingStart(side: nil))
      try await env.journal.append(start)
      let manager = FileManager.default
      let attributes = try manager.attributesOfItem(atPath: url.path)
      let originalMode = try #require(attributes[.posixPermissions] as? NSNumber)
      try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
      defer {
        try? manager.setAttributes([.posixPermissions: originalMode], ofItemAtPath: url.path)
      }
      let reply: String
      switch intent {
      case .stopNursing: reply = await StopNursingIntent().reply(env: env)
      case .lastFeed: reply = await LastFeedIntent().reply(env: env)
      }
      #expect(reply == "Unlock your iPhone once, then try again.")
    }
  }

  @Test(arguments: VolumeUnit.allCases)
  func lastFeedReadsNewestBottleOrNursingWithoutWriting(storedUnit: VolumeUnit) async throws {
    try await Self.withEnvironment { env, _ in
      let now = Date()
      let start = CareEvent(date: now.addingTimeInterval(-3600), kind: .nursingStart(side: .left))
      let bottle = CareEvent(
        date: now.addingTimeInterval(-2700),
        kind: .bottle(amount: Volume(value: 120, unit: storedUnit)))
      let stop = CareEvent(
        date: now.addingTimeInterval(-1800), kind: .nursingStop(startID: start.id))
      let next = CareEvent(date: now.addingTimeInterval(-900), kind: .nursingStart(side: .right))
      let question = LastFeedIntent()
      let emptyAnswer = await question.reply(env: env)
      #expect(emptyAnswer == "No feeds yet.")
      try await env.journal.append(start)
      try await env.journal.append(bottle)
      for unit in VolumeUnit.allCases {
        env.defaults.set(unit.rawValue, forKey: "bottleVolumeUnit")
        let bottleAnswer = await question.reply(env: env)
        let amount = Volume(value: 120, unit: storedUnit).formattedValue(in: unit)
        #expect(bottleAnswer.hasPrefix("Last feed: bottle, \(amount) \(unit.displayName),"))
      }
      try await env.journal.append(stop)
      let endedAnswer = await question.reply(env: env)
      #expect(endedAnswer.localizedCaseInsensitiveContains("nursing"))
      #expect(endedAnswer.contains("left"))
      #expect(endedAnswer.contains("ended"))
      try await env.journal.append(next)
      let runningAnswer = await question.reply(env: env)
      #expect(runningAnswer.contains("right"))
      #expect(runningAnswer.contains("still running"))
      #expect(try await env.journal.load() == [start, bottle, stop, next])
    }
  }
}
