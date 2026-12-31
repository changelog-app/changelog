import Core
import Foundation

struct AccountJournalFiles: Sendable {
  let directory: URL
  var exports: BackupFiles?
  var widgetURL: URL?
  var registrationURL: URL?
  var eraseWidget: @Sendable () throws -> Void = {}

  var storeURLs: [URL] {
    let journals = [
      "CareJournal", "PracticeJournal", "MembershipPracticeJournal", "CaregiverMembership",
      "PushDevice", "PendingDeviceRevocation",
    ]
    return journals.map { directory.appending(path: $0) }
      + [exports?.directory, widgetURL, registrationURL].compactMap { $0 }
  }

  var realJournalAbsent: Bool {
    get throws { try LocalErase.isAbsent(directory.appending(path: "CareJournal")) }
  }

  static let live = Self(
    directory: URL.applicationSupportDirectory, exports: .shared,
    widgetURL: CareWidgetFile.storeURL,
    registrationURL: WidgetCredentials.registrationURL
  ) {
    try CareWidgetFile.erase()
    try WidgetCredentials.eraseStaged()
    try removeLegacyNursingFlag(in: appGroupDefaults)
    try PhoneSettingsReset.run(firstRun: .live)
    SnapshotPublisher.reloadNow()
  }

  static var appGroupDefaults: UserDefaults? {
    UserDefaults(suiteName: "group.com.kivarsha.changelog")
  }

  static func removeLegacyNursingFlag(in defaults: UserDefaults?) throws {
    guard let defaults else { throw CocoaError(.fileWriteNoPermission) }
    defaults.removeObject(forKey: "nursingRunning")
    guard defaults.object(forKey: "nursingRunning") == nil else {
      throw CocoaError(.fileWriteUnknown)
    }
  }

  func cleanUp(
    erase: Bool, journal: isolated Journal, widgetPublisher: SnapshotPublisher
  ) async throws {
    if erase { widgetPublisher.pausePublication() }
    defer { if erase { widgetPublisher.resumePublication() } }
    if erase {
      await widgetPublisher.finishPublication()
      if journal === CareJournal.shared {
        await FeedTimers.clear(practice: false)
      }
      try await exports?.eraseExports()
    }
    let sharing = try SharingJournal.select(directory: directory, realJournal: journal)
    // Before the account goes: an interruption must not leave the old answer standing.
    if !erase { try await sharing.stopSharing() }
    try await cleanPractice(erase: erase, journal: sharing)
    if erase { try eraseWidget() }
    try removeIfPresent(directory.appending(path: "CaregiverMembership"))
    if erase {
      try cleanFolder("PracticeJournal", erase: true)
      try cleanFolder("PushDevice", erase: true)
      try cleanFolder("PendingDeviceRevocation", erase: true)
    }
    try cleanFolder("CareJournal", erase: erase)
    if erase {
      journal.dropCaches()
      try LocalErase.verifyAbsent(storeURLs)
    }
  }

  private func cleanPractice(erase: Bool, journal: isolated Journal) throws {
    try cleanFolder("MembershipPracticeJournal", erase: erase)
    if erase { journal.dropCaches() }
  }

  private func cleanFolder(_ folder: String, erase: Bool) throws {
    let location = directory.appending(path: folder, directoryHint: .isDirectory)
    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
      guard attributes[.type] as? FileAttributeType == .typeDirectory else {
        throw JournalError.invalidLocation
      }
    } catch CocoaError.fileReadNoSuchFile {
      return
    }
    if erase {
      try LocalErase.remove(location)
    } else {
      for sidecar in ["sync-state.json", "confirmed-ids.json"] {
        try removeIfPresent(location.appending(path: sidecar))
      }
      for name in try FileManager.default.contentsOfDirectory(atPath: location.path)
      where name.hasPrefix("live-") && name.hasSuffix(".json") {
        try removeIfPresent(location.appending(path: name))
      }
    }
  }

  private func removeIfPresent(_ url: URL) throws {
    do {
      try FileManager.default.removeItem(at: url)
    } catch CocoaError.fileNoSuchFile {
      // The account may have no local sync state, or cleanup may be retried.
    }
  }
}
