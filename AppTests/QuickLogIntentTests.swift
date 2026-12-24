import Foundation
import Testing

@testable import Core

@MainActor
struct QuickLogIntentTests {
  @MainActor private struct Fixture {
    let suite: String
    let url: URL
    let env: ShortcutEnvironment

    init(readBack: (@Sendable (URL, UInt64) throws -> Data)? = nil) throws {
      let suite = UUID().uuidString
      self.suite = suite
      url = FileManager.default.temporaryDirectory.appending(path: "\(suite)/events.jsonl")
      let journal: Journal
      if let readBack {
        journal = Journal(url: url, readBack: readBack)
      } else {
        journal = Journal(url: url)
      }

      env = ShortcutEnvironment(
        journal: journal, defaults: try #require(UserDefaults(suiteName: suite)),
        publisher: SnapshotPublisher(write: { _ in }, reload: {}),
        modeStore: DemoModeStore(
          applicationSupport: url.deletingLastPathComponent(), realJournal: journal),
        protectedDataAvailable: { false })
    }

    func cleanUp() {
      try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
      env.defaults.removePersistentDomain(forName: suite)
    }
  }

  @Test func quickLogStopsOnlyTheRequestedSession() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let env = fixture.env
    for action: QuickLogAction in [.startNursing, .startPumping, .wet, .dirty, .stopPumping] {
      try await QuickLogIntent(action: action).save(env: env) { .real }
    }
    let events = try await env.journal.load()
    try #require(events.count == 5)
    #expect(
      events.map(\.kind) == [
        .nursingStart(side: nil), .pumpStart, .diaper(.wet), .diaper(.dirty),
        .pumpStop(startID: events[1].id),
      ])
    let stop = QuickLogIntent(action: .stopNursing)
    try await stop.save(env: env) { .real }
    let finished = try await env.journal.load()
    #expect(finished.last?.kind == .nursingStop(startID: events[0].id))
    await #expect(throws: CareIntentError.self) { try await stop.save(env: env) { .real } }
  }

  @Test func quickLogRejectsStaleRealButtonsAndUnverifiedSaves() async throws {
    let fixture = try Fixture(readBack: { _, _ in Data() })
    defer { fixture.cleanUp() }
    let intent = QuickLogIntent(action: .wet)
    for mode: CareWidgetFile.Mode? in [.practice, .membershipPractice, nil] {
      await #expect(throws: CareIntentError.self) {
        try await intent.save(env: fixture.env) { mode }
      }
    }
    let before = try await fixture.env.journal.load()
    #expect(before.isEmpty)
    await #expect(throws: CareIntentError.self) {
      try await intent.save(env: fixture.env) { .real }
    }
  }

  @Test func publicationReloadsAllJournalWidgets() {
    var kinds: [String] = []
    SnapshotPublisher.reloadWidgets { kinds.append($0) }
    #expect(kinds == ["ChangelogCareTimes", "ChangelogNextFeed", "ChangelogQuickLog"])
  }

  @Test(arguments: [true, false])
  func bottleSheetOpensOnceWhenTodayBecomesReady(initiallyActive: Bool) async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let mode = fixture.env.modeStore
    let request = BottleSheetRequest()
    request.pending = try await mode.access()
    if !initiallyActive {
      let inactive = request.candidate(whenReady: false)
      #expect(!(await request.take(inactive, modeStore: mode)))
      #expect(request.pending != nil)
    }
    let active = request.candidate(whenReady: true)
    #expect(await request.take(active, modeStore: mode))
    #expect(request.pending == nil)
    #expect(!(await request.take(active, modeStore: mode)))
  }

  @Test(arguments: [true, false])
  func bottleSheetClearsStaleAndDemoRequests(useDemoToken: Bool) async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let mode = fixture.env.modeStore
    let request = BottleSheetRequest()
    request.pending = try await mode.access()
    let session = try await mode.beginEntry(wasSignedIn: false)
    try await mode.seed(session.id)
    try await mode.activate(session.id)
    if useDemoToken {
      request.pending = try await mode.access()
    } else {
      try await mode.beginExit(session.id)
      try await mode.eraseWorkspace(session.id)
      try await mode.finishCleanup(session.id)
    }
    let candidate = request.candidate(whenReady: true)
    #expect(!(await request.take(candidate, modeStore: mode)))
    #expect(request.pending == nil)
  }
}

extension CareShortcutsTests {
  @Test func activeDemoRefusesReadsWritesAndStaleWidgetActions() async throws {
    let probe = SnapshotProbe()
    try await Self.withEnvironment(publisher: probe.publisher()) { env, url in
      try await env.journal.append(CareEvent(kind: .bottle(amount: nil)))
      let before = try Data(contentsOf: url)
      let session = try await env.modeStore.beginEntry(wasSignedIn: false)
      try await env.modeStore.seed(session.id)
      try await env.modeStore.activate(session.id)
      let demoAccess = try await env.modeStore.access()
      let demoBefore = try await env.modeStore.withJournal(demoAccess) { try $0.load() }

      let refusal = ShortcutEnvironment.demoReply
      #expect(await LastFeedIntent().reply(env: env) == refusal)
      #expect(await StartNursingIntent().reply(env: env) == refusal)
      #expect(await StopNursingIntent().reply(env: env) == refusal)
      #expect(await LogPumpIntent().reply(env: env) == refusal)
      let bottle = await #expect(throws: CareIntentError.self) {
        try await LogBottleIntent().reply(env: env)
      }
      #expect(bottle?.message == refusal)
      let widget = await #expect(throws: CareIntentError.self) {
        try await QuickLogIntent(action: .wet).save(env: env) { .real }
      }
      #expect(widget?.message == refusal)
      #expect(try Data(contentsOf: url) == before)
      let demoAfter = try await env.modeStore.withJournal(demoAccess) { try $0.load() }
      #expect(demoAfter == demoBefore)
      #expect(probe.calls.isEmpty)
    }
  }

  @Test func timerChoiceCannotSaveAfterDemoRoundTrip() async throws {
    try await Self.withEnvironment { env, url in
      try await env.journal.append(CareEvent(kind: .nursingStart(side: nil)))
      try await env.journal.append(CareEvent(kind: .pumpStart))
      let before = try Data(contentsOf: url)

      let reply = try await StopTimerIntent().reply(env: env) {
        let session = try await env.modeStore.beginEntry(wasSignedIn: false)
        try await env.modeStore.seed(session.id)
        try await env.modeStore.activate(session.id)
        try await env.modeStore.beginExit(session.id)
        try await env.modeStore.eraseWorkspace(session.id)
        try await env.modeStore.finishCleanup(session.id)
        return .both
      }
      #expect(reply == ShortcutEnvironment.demoReply)
      #expect(try Data(contentsOf: url) == before)
    }
  }

  @Test func unreadableModeRecordRefusesLastFeedAndLogging() async throws {
    try await Self.withEnvironment { env, url in
      let directory = url.deletingLastPathComponent().appending(path: "DemoMode")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data("invalid".utf8).write(to: directory.appending(path: "state.json"))
      #expect(await LastFeedIntent().reply(env: env) == ShortcutEnvironment.demoReply)
      #expect(await StartPumpingIntent().reply(env: env) == ShortcutEnvironment.demoReply)
      #expect(!FileManager.default.fileExists(atPath: url.path))
    }
  }
}
