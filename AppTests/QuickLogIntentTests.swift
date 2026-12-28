import Foundation
import Testing

@testable import Core

@MainActor
struct QuickLogIntentTests {
  @MainActor private struct Fixture {
    let suite: String
    let url: URL
    let env: ShortcutEnvironment

    init(
      readBack: (@Sendable (URL, UInt64) throws -> Data)? = nil,
      publisher: SnapshotPublisher = SnapshotPublisher(write: { _ in }, reload: {})
    ) throws {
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
        publisher: publisher,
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
    for action: QuickLogAction in [.startNursing, .wet, .dirty] {
      try await QuickLogIntent(action: action).save(env: env) { .real }
    }
    let events = try await env.journal.load()
    try #require(events.count == 3)
    #expect(events.map(\.kind) == [.nursingStart(side: nil), .diaper(.wet), .diaper(.dirty)])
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

  @Test(arguments: [true, false])
  func mixedTapWhileLockedConfirmsOnlyAVerifiedSave(verified: Bool) async throws {
    let group = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let publisher = SnapshotPublisher(
      write: { _ in }, reload: {}, confirmationContainer: group)
    let unverified: @Sendable (URL, UInt64) throws -> Data = { _, _ in Data() }
    let fixture = try Fixture(readBack: verified ? nil : unverified, publisher: publisher)
    defer {
      fixture.cleanUp()
      try? FileManager.default.removeItem(at: group)
    }
    let intent = QuickLogIntent(action: .mixed)
    if verified {
      try await intent.save(env: fixture.env) { .real }
      let events = try await fixture.env.journal.load()
      #expect(events.map(\.kind) == [CareEvent.Kind.diaper(.mixed)])
    } else {
      await #expect(throws: CareIntentError.self) {
        try await intent.save(env: fixture.env) { .real }
      }
    }
    await publisher.finishPublication()
    let taps = CareWidgetFile.confirmation(in: group)
    #expect(taps?.mixed == (verified ? 1 : nil))
    #expect((taps == nil) == !verified)
  }

  @Test func publicationReloadsAllJournalWidgets() {
    var kinds: [String] = []
    SnapshotPublisher.reloadWidgets { kinds.append($0) }
    #expect(kinds == ["ChangelogCareTimes", "ChangelogNextFeed", "ChangelogQuickLog"])
  }

  /// A widget drawn by an older version can still offer these. Nothing may be written for them.
  @Test func pumpNeverSavesFromAWidget() {
    #expect(QuickLogAction(rawValue: "startPumping") == nil)
    #expect(QuickLogAction(rawValue: "stopPumping") == nil)
    #expect(QuickLogFace.action(.pump, nursing: true) == nil)
  }

  @Test func theLastRequestedSheetOpens() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let mode = fixture.env.modeStore
    let request = LogSheetRequest()
    for sheet in [LogSheetRequest.Sheet.bottle, .pump] {
      request.open(sheet, access: try await mode.access())
    }
    #expect(request.sheet == .pump)
    #expect(await request.take(request.candidate(whenReady: true), modeStore: mode))
    #expect(request.pending == nil)
  }

  @Test(arguments: [true, false])
  func bottleSheetOpensOnceWhenTodayBecomesReady(initiallyActive: Bool) async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let mode = fixture.env.modeStore
    let request = LogSheetRequest()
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
    let request = LogSheetRequest()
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
  @Test(arguments: [MilkType.breastMilk, .formula, nil])
  func repeatPreservesExactVolumeAndOnlyTheSelectedBottlesMilk(milk: MilkType?) async throws {
    let probe = SnapshotProbe()
    try await Self.withEnvironment(publisher: probe.publisher()) { env, _ in
      let date = Date.now.addingTimeInterval(-60)
      let amount = Volume(value: 18.125, unit: .fluidOunces)
      let source = CareEvent(date: date, kind: .bottle(amount: amount, milk: milk), by: UUID())
      try await env.journal.append(source)
      try await env.journal.append(CareEvent(kind: .bottle(amount: nil, milk: .formula)))
      try await env.journal.append(
        CareEvent(
          date: date.addingTimeInterval(-60),
          kind: .bottle(amount: Volume(value: 80, unit: .milliliters))))

      let saved = try await LogLastBottleIntent().save(env: env) { .real }
      #expect(saved)
      let events = try await env.journal.load()
      #expect(events.count == 4)
      let repeated = try #require(events.last)
      #expect(repeated.id != source.id)
      #expect(repeated.date > source.date)
      #expect(repeated.by == nil)
      #expect(repeated.kind == source.kind)
      #expect(probe.calls == [.write(feed: repeated.date, diaper: nil), .reload])
    }
  }

  @Test func repeatUsesEditedBottleAndSkipsDeletedBottle() async throws {
    try await Self.withEnvironment { env, _ in
      let date = Date.now.addingTimeInterval(-60)
      let edited = CareEvent(date: date, kind: .bottle(amount: nil))
      let removed = CareEvent(kind: .bottle(amount: Volume(value: 120, unit: .milliliters)))
      let amount = Volume(value: 95, unit: .milliliters)
      let replacement = Entry.bottle(date: date, amount: amount, milk: .breastMilk)
      try await env.journal.append(edited)
      try await env.journal.append(removed)
      try await env.journal.append(
        CareEvent(kind: .correction(entryID: edited.id, replacement: replacement)))
      try await env.journal.append(
        CareEvent(kind: .correction(entryID: removed.id, replacement: nil)))

      let saved = try await LogLastBottleIntent().save(env: env) { .real }
      #expect(saved)
      let events = try await env.journal.load()
      #expect(events.last?.kind == .bottle(amount: amount, milk: .breastMilk))
    }
  }

  @Test func bottleSheetFallbackDoesNotSaveOrPublish() async throws {
    let probe = SnapshotProbe()
    try await Self.withEnvironment(publisher: probe.publisher()) { env, _ in
      let intent = LogLastBottleIntent()
      let empty = try await intent.save(env: env) { .real }
      #expect(!empty)
      #expect(try await env.journal.load().isEmpty)
      try await env.journal.append(CareEvent(kind: .bottle(amount: nil)))
      for value in [0.0, -1.0] {
        try await env.journal.append(
          CareEvent(kind: .bottle(amount: Volume(value: value, unit: .milliliters))))
      }
      let before = try await env.journal.load()
      let unusable = try await intent.save(env: env) { .real }
      #expect(!unusable)
      #expect(try await env.journal.load() == before)
      #expect(probe.calls.isEmpty)
    }
  }

  @Test func repeatRejectsPracticeAndMissingMode() async throws {
    try await Self.withEnvironment { env, _ in
      let source = CareEvent(kind: .bottle(amount: Volume(value: 90, unit: .milliliters)))
      try await env.journal.append(source)
      for mode: CareWidgetFile.Mode? in [.practice, .membershipPractice, nil] {
        await #expect(throws: CareIntentError.self) {
          try await LogLastBottleIntent().save(env: env) { mode }
        }
      }
      #expect(try await env.journal.load() == [source])
    }
  }

  @Test func repeatReadBackFailureNeitherPublishesNorOpensSheet() async throws {
    let probe = SnapshotProbe()
    let readBack: @Sendable (URL, UInt64) -> Data = { _, _ in Data() }
    try await Self.withEnvironment(readBack: readBack, publisher: probe.publisher()) { env, url in
      try await Journal(url: url).append(
        CareEvent(kind: .bottle(amount: Volume(value: 90, unit: .milliliters))))
      await #expect(throws: CareIntentError.self) {
        try await LogLastBottleIntent().save(env: env) { .real }
      }
      #expect(probe.calls.isEmpty)
    }
  }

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
      let repeated = await #expect(throws: CareIntentError.self) {
        try await LogLastBottleIntent().save(env: env) { .real }
      }
      #expect(repeated?.message == refusal)
      #expect(try Data(contentsOf: url) == before)
      let demoAfter = try await env.modeStore.withJournal(demoAccess) { try $0.load() }
      #expect(demoAfter == demoBefore)
      #expect(probe.calls.isEmpty)
    }
  }

  @Test func stopCannotSaveAfterDemoRoundTrip() async throws {
    try await Self.withEnvironment { env, url in
      try await env.journal.append(CareEvent(kind: .nursingStart(side: nil)))
      let before = try Data(contentsOf: url)

      let timer = try await NursingTimer(env: env)
      let session = try await env.modeStore.beginEntry(wasSignedIn: false)
      try await env.modeStore.seed(session.id)
      try await env.modeStore.activate(session.id)
      try await env.modeStore.beginExit(session.id)
      try await env.modeStore.eraseWorkspace(session.id)
      try await env.modeStore.finishCleanup(session.id)
      let reply = await timer.stop(env: env, idle: "")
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
      #expect(await StartNursingIntent().reply(env: env) == ShortcutEnvironment.demoReply)
      #expect(!FileManager.default.fileExists(atPath: url.path))
    }
  }
}
