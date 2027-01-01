import Core
import Foundation
import Observation
import Testing

#if DEBUG
  @MainActor
  struct SettingsSyncSetupTests {
    @Test func switchRequiresSignInThenRecoversExistingLog() async throws {
      let directory = try directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let wire = SharingWire()
      let setup = SettingsSyncSetup()
      let flow = makeFlow(directory, wire)
      await setup.start(flow)
      #expect(setup.destination == .account)
      try await flow.account.signIn()
      await setup.finishSignIn(true, flow: flow)
      #expect(setup.destination == .caregivers)
      guard case .home = flow.page else {
        Issue.record("Expected path choice")
        return
      }
      #expect(flow.liveMembership == nil)

      flow.startCreate()
      await flow.submit(name: "Sage")
      let member = try #require(flow.liveMembership)
      setup.destination = nil
      let resumed = makeFlow(directory, wire)
      await setup.start(resumed)
      try await resumed.account.signIn()
      await setup.finishSignIn(true, flow: resumed)
      #expect(setup.destination == .caregivers)
      #expect(resumed.liveMembership == member)
      guard case .owner = resumed.page else {
        Issue.record("Expected owner roster")
        return
      }
    }

    @Test(arguments: [true, false])
    func backingOutOrUnsuccessfulSignInClearsIntent(back: Bool) async throws {
      let directory = try directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let setup = SettingsSyncSetup()
      let flow = makeFlow(directory, SharingWire())
      await setup.start(flow)
      if back {
        setup.destination = nil
      } else {
        await setup.finishSignIn(false, flow: flow)
      }
      try await flow.account.signIn()
      await setup.finishSignIn(true, flow: flow)
      #expect(setup.destination == (back ? nil : .account))
      #expect(flow.recordedUser == nil)
    }

    @Test(arguments: [true, false])
    func switchOffRequiresRoleAndConfirmedExit(owner: Bool) async throws {
      let server = PretendLogServer()
      let (creator, partner) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await creator.create()
      try await partner.join(creator)
      let (phone, setup) = (owner ? creator : partner, SettingsSyncSetup())
      let (flow, member) = (phone.flow, try #require(phone.flow.liveMembership))
      flow.page = .opening
      phone.wire.before["log_status"] = { throw URLError(.notConnectedToInternet) }
      await setup.requestOff(flow)
      #expect(setup.pending == nil && setup.failure != nil && flow.liveMembership == member)
      phone.wire.before = [:]
      await setup.requestOff(flow)
      let request = try #require(setup.pending)
      #expect(request.member == member && request.owner == owner)
      await setup.confirmOff(request, flow: flow)
      #expect(setup.pending == nil && setup.failure == nil && phone.member == nil)
      #expect(flow.sharingEnded)
    }

    private func directory() throws -> URL {
      try FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appending(path: UUID().uuidString)
    }

    private func makeFlow(_ root: URL, _ wire: SharingWire) -> CaregiverFlow {
      let account = SessionAccountService(
        state: .signedOut, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in })
      return CaregiverFlow(
        account: account, client: wire.client, directory: root, project: "test",
        realJournal: Journal(url: root.appending(path: "private/events.jsonl")),
        recoveryKey: { marker, _, _ in marker })
    }
  }
#endif

@MainActor
struct SharingDiagnosticsTests {
  @Test func exportIncludesOnlyTheSharedHealthWord() {
    let roster = [
      SharingStatus.Member(displayName: "Robin", isSelf: true, isOwner: true),
      SharingStatus.Member(displayName: "Sage", isSelf: false, isOwner: false),
    ]
    let status = SharingStatus(
      phase: .active, roster: roster,
      diagnostics: SyncDiagnostics(lastSync: .now, status: .synced))
    #expect(status.value.contains("Sage"))
    let report = DiagnosticsReport(
      version: "1", build: "2", iOSVersion: "27", syncState: status.reportState,
      backupShared: false, account: .signedIn)
    #expect(
      report.text == """
        App version: 1
        Build: 2
        iOS version: 27
        Sync state: synced
        Last backup shared: no
        account: signedIn
        """)
  }
}

@MainActor
struct SettingsTests {
  @Test func clockRefreshAdmitsFutureFeedWithoutChangingJournal() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    try await journal.append(CareEvent(date: start, kind: .bottle(amount: nil)))
    var now = start - 1
    let store = QuickLogStore(
      source: .local(journal), widgetPublisher: .disabled, clock: { now })
    await store.refresh()
    let summary = try #require(store.summary)
    #expect(summary.nextFeedStart(after: store.estimateNow) == start)
    now = start
    await store.refreshEstimate()
    #expect(store.summary == summary)
    #expect(store.estimateNow == start)
    #expect(summary.nextFeedStart(after: store.estimateNow) == nil)
  }

  /// After hours in the background the first frame may still carry the tick from before.
  @Test func returningCorrectsTimesWithoutReadingJournal() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let expected = start + 7200
    try await journal.append(CareEvent(date: start, kind: .note("Synthetic")))
    try await journal.append(CareEvent(date: start, kind: .bottle(amount: nil)))
    try await journal.append(CareEvent(date: expected, kind: .bottle(amount: nil)))
    var now = start + 60
    let store = QuickLogStore(
      source: .local(journal), widgetPublisher: .disabled, clock: { now })
    await store.refresh()
    let summary = try #require(store.summary)
    let staleTick = now
    #expect(FeedText.ago(start, now: store.journalNow(tick: staleTick)) == "1min ago")
    #expect(summary.nextFeedStart(after: store.estimateNow) == expected)

    try await journal.append(CareEvent(date: start + 120, kind: .diaper(.wet)))
    now = start + 3 * 3600
    store.updateEstimateClock()
    let shown = store.journalNow(tick: staleTick)
    #expect(FeedText.ago(start, now: shown) == "3h ago")
    #expect(shown.timeIntervalSince(start) == 3 * 3600)
    #expect(summary.nextFeedStart(after: store.estimateNow) == nil)
    #expect(store.summary == summary)
    #expect(store.journalNow(tick: now + 1) == now + 1)
  }

  @Test func settingsReadAndKeepExistingStoredKeys() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appending(path: suite)
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: folder)
    }
    defaults.set(150, forKey: "nextFeedIntervalMinutes")
    defaults.set("on", forKey: "nightPalette")
    defaults.set("fluidOunces", forKey: "bottleVolumeUnit")
    defaults.set("imperial", forKey: "growthUnits")
    let original = try #require(defaults.persistentDomain(forName: suite))
    let preferences = SettingsPreferences(defaults: defaults)
    #expect(preferences.estimatePreference == .fixed(150))
    #expect(preferences.volumeUnit == .fluidOunces)
    #expect(preferences.growthUnits == .imperial)
    let afterRead = try #require(defaults.persistentDomain(forName: suite))
    #expect(NSDictionary(dictionary: afterRead) == NSDictionary(dictionary: original))

    preferences.fixedInterval = 240
    preferences.volumeUnit = .milliliters
    preferences.growthUnits = .metric
    #expect(defaults.integer(forKey: "nextFeedIntervalMinutes") == 240)
    #expect(defaults.string(forKey: "nightPalette") == "on")
    #expect(defaults.string(forKey: "growthUnits") == "metric")
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let shortcut = ShortcutEnvironment(
      journal: journal, defaults: defaults, publisher: .discarding,
      modeStore: DemoModeStore(applicationSupport: folder, realJournal: journal))
    #expect(shortcut.volume(30).unit == .milliliters)
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    let backup = try await store.backup(
      volumeUnit: preferences.volumeUnit, growthUnits: preferences.growthUnits)
    #expect(backup.volumeUnit == .milliliters)
    #expect(backup.growthUnits == .metric)
  }

  @Test func onlyCompletedSuccessfulSharesStoreADate() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = Date(timeIntervalSince1970: 123)
    let later = first.addingTimeInterval(60)

    SettingsPreferences.recordBackupShare(
      completed: false, failed: false, defaults: defaults, now: first)
    #expect(SettingsPreferences.lastBackupSharedAt(defaults: defaults) == nil)
    SettingsPreferences.recordBackupShare(
      completed: true, failed: false, defaults: defaults, now: first)
    SettingsPreferences.recordBackupShare(
      completed: true, failed: true, defaults: defaults, now: later)
    SettingsPreferences.recordBackupShare(
      completed: false, failed: false, defaults: defaults, now: later)
    #expect(defaults.object(forKey: "lastBackupSharedAt") as? Date == first)
  }
}

extension SettingsTests {
  @Test func widgetPreferencesOnlyRepublishTheCurrentProjection() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appending(path: suite)
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: folder)
    }
    defaults.set(150, forKey: "nextFeedIntervalMinutes")
    defaults.set(180, forKey: "nextFeedLastFixedMinutes")
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    try await journal.append(CareEvent(date: start, kind: .bottle(amount: nil)))
    let probe = SnapshotProbe()
    let store = QuickLogStore(
      source: .local(journal), widgetPublisher: probe.publisher(suite: suite),
      clock: { start + 3600 })
    await store.refresh()
    try #require(store.phase == .ready)
    try #require(probe.snapshot?.nextFeedAround == start + 150 * 60)
    let calls = probe.calls
    withObservationTracking {
      _ = store.phase
    } onChange: {
      Issue.record("Preference changes must not change the journal phase")
    }

    // A reload would pick up this later start instead of using the current summary.
    try await journal.append(CareEvent(date: start + 1800, kind: .bottle(amount: nil)))
    defaults.set(VolumeUnit.fluidOunces.rawValue, forKey: "bottleVolumeUnit")
    try await waitForSnapshot(probe: probe) { $0.volumeUnit == .fluidOunces }
    await store.publisher.finishPublication()
    #expect(probe.snapshot?.nextFeedAround == start + 150 * 60)
    #expect(
      Array(probe.calls.dropFirst(calls.count)) == [.write(feed: start, diaper: nil), .reload])

    defaults.set(VolumeUnit.fluidOunces.rawValue, forKey: "bottleVolumeUnit")
    defaults.set(GrowthUnits.imperial.rawValue, forKey: "growthUnits")
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    await store.publisher.finishPublication()
    #expect(probe.calls.count == calls.count + 2)
    defaults.set("automatic", forKey: "nextFeedEstimateMode")
    try await waitForEstimate(start + 180 * 60, probe: probe)
    #expect(probe.snapshot?.generatedAt == store.estimateNow)
    #expect(store.events.count == 1)
    #expect(store.phase == .ready)
  }

  @Test func livePreferencesUpdateAllSurfacesWithoutAnotherSave() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appending(path: suite)
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: folder)
    }
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let bottle = CareEvent(
      date: Date(timeIntervalSince1970: 1_700_000_000),
      kind: .bottle(amount: Volume(value: 2, unit: .fluidOunces)))
    try await journal.append(bottle)
    let probe = SnapshotProbe()
    let store = QuickLogStore(journal: journal, publisher: probe.publisher(suite: suite))
    await store.refresh()
    let original = try #require(probe.snapshot)
    #expect(original.nextFeedAround == bottle.date.addingTimeInterval(180 * 60))
    #expect(original.volumeUnit == .milliliters)

    for offset in 1...5 {
      let earlier = bottle.date.addingTimeInterval(-Double(offset) * 120 * 60)
      try await journal.append(CareEvent(date: earlier, kind: bottle.kind))
    }
    let events = try await journal.load()
    await store.refresh()
    defaults.set(150, forKey: "nextFeedIntervalMinutes")
    defaults.set(VolumeUnit.fluidOunces.rawValue, forKey: "bottleVolumeUnit")
    try await waitForSnapshot(probe: probe) {
      $0.nextFeedAround == bottle.date + 150 * 60 && $0.volumeUnit == .fluidOunces
    }
    let updated = try #require(probe.snapshot)
    #expect(updated.nextFeedAround == bottle.date.addingTimeInterval(150 * 60))
    #expect(updated.volumeUnit == .fluidOunces)

    defaults.set("automatic", forKey: "nextFeedEstimateMode")
    try await waitForEstimate(bottle.date + 120 * 60, probe: probe)
    let automatic = try #require(probe.snapshot)
    let summary = try #require(store.summary)
    let today = summary.nextFeedEstimate(
      preference: SettingsPreferences(defaults: defaults).estimatePreference,
      now: store.estimateNow, calendar: .current)
    #expect(today.basis == .learned)
    let line = DayLineModel(
      window: bottle.date..<(bottle.date + 86400), entries: store.entries, runningIDs: [])
    #expect(line.estimate(today.estimate, isCurrent: true) == automatic.nextFeedAround)
    #expect(try await journal.load() == events)
  }

  private func waitForEstimate(_ expected: Date, probe: SnapshotProbe) async throws {
    try await waitForSnapshot(probe: probe) { $0.nextFeedAround == expected }
  }

  private func waitForSnapshot(
    probe: SnapshotProbe, _ ready: @escaping (WidgetSnapshot) -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !(probe.snapshot.map(ready) ?? false) && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(probe.snapshot.map(ready) == true)
  }

  @Test func diagnosticsContainOnlyAllowedFieldsAndAccountWord() {
    let states: [(AccountState, String)] = [
      (.notConfigured, "notConfigured"), (.signedOut, "signedOut"), (.signedIn, "signedIn"),
      (
        .deletionRecovery(confirmed: true, eraseRequested: false, canRetryRemote: false),
        "deletionRecovery"
      ),
      (
        .deletionRecovery(confirmed: false, eraseRequested: true, canRetryRemote: true),
        "deletionRecovery"
      ),
      (.recoveryUnavailable, "recoveryUnavailable"),
    ]
    for (state, word) in states {
      let report = DiagnosticsReport(
        version: "1.2", build: "7", iOSVersion: "26.0", syncState: .waiting, backupShared: true,
        account: state)
      #expect(
        report.text == """
          App version: 1.2
          Build: 7
          iOS version: 26.0
          Sync state: waiting
          Last backup shared: yes
          account: \(word)
          """)
    }
    let noShare = DiagnosticsReport(
      version: "1.2", build: "7", iOSVersion: "26.0", syncState: .off, backupShared: false,
      account: .notConfigured)
    #expect(
      noShare.text.hasSuffix("Sync state: off\nLast backup shared: no\naccount: notConfigured"))
  }
}
