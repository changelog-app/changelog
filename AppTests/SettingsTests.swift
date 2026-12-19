import Core
import Foundation
import Testing

@MainActor
struct SettingsTests {
  @Test func estimateToggleUsesDefaultOnlyWhenOff() {
    #expect(SettingsPreferences.estimateInterval(enabled: true, current: 0) == 180)
    #expect(SettingsPreferences.estimateInterval(enabled: true, current: 150) == 150)
    #expect(SettingsPreferences.estimateInterval(enabled: false, current: 180) == 0)
    #expect(SettingsPreferences.estimateInterval(enabled: false, current: 0) == 0)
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
    #expect(preferences.intervalMinutes == 150)
    #expect(preferences.nightSetting == .on)
    #expect(preferences.volumeUnit == .fluidOunces)
    #expect(preferences.growthUnits == .imperial)
    let afterRead = try #require(defaults.persistentDomain(forName: suite))
    #expect(NSDictionary(dictionary: afterRead) == NSDictionary(dictionary: original))

    preferences.intervalMinutes = 240
    preferences.nightSetting = .off
    preferences.volumeUnit = .milliliters
    preferences.growthUnits = .metric
    #expect(defaults.integer(forKey: "nextFeedIntervalMinutes") == 240)
    #expect(defaults.string(forKey: "nightPalette") == "off")
    #expect(defaults.string(forKey: "growthUnits") == "metric")
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let shortcut = ShortcutEnvironment(journal: journal, defaults: defaults, publisher: .discarding)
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

  @Test func activeRefreshUsesCurrentWidgetPreferencesWithoutAnotherSave() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appending(path: suite)
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: folder)
    }
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let bottle = CareEvent(kind: .bottle(amount: Volume(value: 2, unit: .fluidOunces)))
    try await journal.append(bottle)
    let probe = SnapshotProbe()
    let store = QuickLogStore(journal: journal, publisher: probe.publisher(suite: suite))
    await store.refresh()
    let original = try #require(probe.snapshot)
    #expect(original.nextFeedAround == nil)
    #expect(original.volumeUnit == .milliliters)

    defaults.set(150, forKey: "nextFeedIntervalMinutes")
    defaults.set(VolumeUnit.fluidOunces.rawValue, forKey: "bottleVolumeUnit")
    await store.refresh()
    let updated = try #require(probe.snapshot)
    #expect(updated.nextFeedAround == bottle.date.addingTimeInterval(150 * 60))
    #expect(updated.volumeUnit == .fluidOunces)
    #expect(try await journal.load() == [bottle])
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
