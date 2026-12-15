import Foundation
import Testing

@testable import Core

@MainActor
struct CareShortcutsTests {
  private func withEnvironment(
    readBack: (@Sendable (URL, UInt64) throws -> Data)? = nil,
    publisher: SnapshotPublisher = .discarding,
    _ test: @MainActor (ShortcutEnvironment) async throws -> Void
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
      ShortcutEnvironment(journal: journal, defaults: defaults) {
        await CareLog.commit($0, journal: $1, publisher: publisher)
      })
  }

  @Test(arguments: VolumeUnit.allCases)
  func bottleUsesStoredUnit(unit: VolumeUnit) async throws {
    try await withEnvironment { env in
      env.defaults.set(unit.rawValue, forKey: "bottleVolumeUnit")
      var bottle = LogBottleIntent()
      bottle.amount = 2.5
      let reply = try await bottle.reply(env: env)
      #expect(reply == "Bottle saved on this iPhone.")
      let kinds = try await env.journal.load().map(\.kind)
      #expect(kinds == [.bottle(amount: Volume(value: 2.5, unit: unit))])
    }
  }

  @Test func omittedAmountAppearsAfterQuickLogRefresh() async throws {
    try await withEnvironment { env in
      let existing = CareEvent(kind: .diaper(.wet))
      try await env.journal.append(existing)
      let store = QuickLogStore(journal: env.journal, publisher: .discarding)
      await store.refresh()
      #expect(store.summary?.lastBottle == nil)
      let reply = try await LogBottleIntent().reply(env: env)
      #expect(reply == "Bottle saved on this iPhone.")
      await store.refresh()
      #expect(store.summary?.lastBottle?.kind == .bottle(amount: nil))
      let events = try await env.journal.load()
      #expect(events.count == 2)
      #expect(events.first == existing)
    }
  }

  @Test(arguments: [0.0, -1.0, Double.infinity, Double.nan])
  func invalidBottleAmountDoesNotWrite(amount: Double) async throws {
    try await withEnvironment { env in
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
    try await withEnvironment(publisher: probe.publisher()) { env in
      let stop = StopNursingIntent()
      let none = await stop.reply(env: env)
      #expect(none == "No feed is running.")
      var start = StartNursingIntent()
      start.side = .right
      let started = await start.reply(env: env)
      #expect(started == "Feed saved on this iPhone.")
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
      #expect(stopped == "Feed saved on this iPhone.")
      let kinds = try await env.journal.load().map(\.kind)
      #expect(kinds == [first.kind, .nursingStop(startID: first.id)])
    }
  }

  @Test func staleStopLeavesReplacementFeedRunning() async throws {
    try await withEnvironment { environment in
      var env = environment
      let first = CareEvent(kind: .nursingStart(side: nil))
      let stop = CareEvent(kind: .nursingStop(startID: first.id))
      let replacement = CareEvent(kind: .nursingStart(side: .right))
      try await env.journal.append(first)
      env.commit = { event, journal in
        #expect(event.kind == stop.kind)
        #expect(await environment.commit(stop, journal) == .saved)
        #expect(await environment.commit(replacement, journal) == .saved)
        return await environment.commit(event, journal)
      }

      let reply = await StopNursingIntent().reply(env: env)
      #expect(reply == "The running feed changed. Open Changelog to check.")
      let events = try await env.journal.load()
      #expect(events == [first, stop, replacement])
      #expect(Summary(events: events).openNursing == replacement)
    }
  }

  @Test func unreadableJournalReturnsFeedFailureReplies() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "events.jsonl")
    let journal = Journal(url: url)
    _ = try await journal.load()
    let invalid = Data("invalid\n".utf8)
    try invalid.write(to: url)
    let env = ShortcutEnvironment(journal: journal, defaults: .standard) { _, _ in
      Issue.record("An unreadable journal must not reach commit")
      return .notConfirmed
    }

    let stopped = await StopNursingIntent().reply(env: env)
    let lastFeed = await LastFeedIntent().reply(env: env)
    #expect(stopped == "Couldn't save the feed. Open Changelog to check.")
    #expect(lastFeed == "Couldn't read the last feed. Open Changelog to check.")
    #expect(try Data(contentsOf: url) == invalid)
  }

  @Test func logsMixedDiaper() async throws {
    try await withEnvironment { env in
      var diaper = LogDiaperIntent()
      diaper.kind = .mixed
      let reply = await diaper.reply(env: env)
      #expect(reply == "Mixed diaper saved on this iPhone.")
      let kinds = try await env.journal.load().map(\.kind)
      #expect(kinds == [.diaper(.mixed)])
    }
  }

  @Test func unverifiedBottleGetsFailureReplyEvenWhenBytesLanded() async throws {
    let mismatch: @Sendable (URL, UInt64) throws -> Data = { _, _ in Data() }
    try await withEnvironment(readBack: mismatch) { env in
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

  @Test func unverifiedDiaperReturnsFailureDialog() async throws {
    let mismatch: @Sendable (URL, UInt64) throws -> Data = { _, _ in Data() }
    try await withEnvironment(readBack: mismatch) { env in
      var diaper = LogDiaperIntent()
      diaper.kind = .wet
      let reply = await diaper.reply(env: env)
      #expect(reply == "Couldn't save the diaper. Open Changelog to check.")
    }
  }

  @Test func firstUnlockUsesSameWordingForThrownErrorAndSiriDialog() async throws {
    try await withEnvironment { environment in
      var env = environment
      env.commit = { _, _ in .needsFirstUnlock }
      let error = await #expect(throws: CareIntentError.self) {
        try await LogBottleIntent().reply(env: env)
      }
      let reply = await StartNursingIntent().reply(env: env)
      #expect(error?.errorDescription == "Unlock your iPhone once, then try again.")
      #expect(reply == error?.errorDescription)
      let events = try await env.journal.load()
      #expect(events.isEmpty)
    }
  }

  @Test func lastFeedReadsNewestBottleOrNursingWithoutWriting() async throws {
    try await withEnvironment { env in
      let now = Date()
      let start = CareEvent(date: now.addingTimeInterval(-3600), kind: .nursingStart(side: .left))
      let bottle = CareEvent(
        date: now.addingTimeInterval(-2700),
        kind: .bottle(amount: Volume(value: 120, unit: .milliliters)))
      let stop = CareEvent(
        date: now.addingTimeInterval(-1800), kind: .nursingStop(startID: start.id))
      let next = CareEvent(date: now.addingTimeInterval(-900), kind: .nursingStart(side: .right))
      let question = LastFeedIntent()
      let emptyAnswer = await question.reply(env: env)
      #expect(emptyAnswer == "No feeds yet.")
      try await env.journal.append(start)
      try await env.journal.append(bottle)
      let bottleAnswer = await question.reply(env: env)
      #expect(bottleAnswer.localizedCaseInsensitiveContains("bottle"))
      #expect(bottleAnswer.contains("120 mL"))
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
