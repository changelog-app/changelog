import Core
import Foundation
import WidgetKit

struct AccountJournalFiles: Sendable {
  let directory: URL
  var eraseWidget: @Sendable () throws -> Void = {}

  static let live = Self(directory: URL.applicationSupportDirectory) {
    // Drain verified publications before erasing; none may recreate the old snapshot.
    try SnapshotPublisher.live.queue.sync {
      try CareWidgetFile.erase()
      NursingRunningFlag.publish(false)
      WidgetCenter.shared.reloadTimelines(ofKind: CareWidgetFile.kind)
    }
  }

  func cleanUp(erase: Bool, journal: isolated Journal) async throws {
    let sharing = try SharingJournal.select(directory: directory, realJournal: journal)
    try await cleanPractice(erase: erase, journal: sharing)
    if erase { try eraseWidget() }
    try removeIfPresent(directory.appending(path: "CaregiverMembership"))
    if erase { try cleanFolder("PracticeJournal", erase: true) }
    try cleanFolder("CareJournal", erase: erase)
  }

  private func cleanPractice(erase: Bool, journal: isolated Journal) throws {
    try cleanFolder("MembershipPracticeJournal", erase: erase)
    if !erase {
      let folder = directory.appending(
        path: "MembershipPracticeJournal", directoryHint: .isDirectory)
      guard FileManager.default.fileExists(atPath: folder.path) else { return }
      for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
      where name.hasPrefix("live-") && name.hasSuffix(".json") {
        try removeIfPresent(folder.appending(path: name))
      }
    }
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
      try removeIfPresent(location)
    } else {
      // Keep local write receipts with the journal so signing back in cannot repeat an archive.
      for sidecar in ["sync-state.json", "confirmed-ids.json"] {
        try removeIfPresent(location.appending(path: sidecar))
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
