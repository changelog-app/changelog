import Core
import Foundation
import WidgetKit

struct AccountJournalFiles: Sendable {
  let directory: URL
  var eraseWidget: @Sendable () throws -> Void = {}

  static let live = Self(directory: URL.applicationSupportDirectory) {
    try CareWidgetFile.erase()
    NursingRunningFlag.publish(false)
    WidgetCenter.shared.reloadTimelines(ofKind: CareWidgetFile.kind)
  }

  // Serialize with app and shortcut writes to the real journal.
  func cleanUp(erase: Bool, journal: isolated Journal) throws {
    if erase { try eraseWidget() }
    for folder in erase ? ["PracticeJournal", "CareJournal"] : ["CareJournal"] {
      let location = directory.appending(path: folder, directoryHint: .isDirectory)
      do {
        let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
          throw JournalError.invalidLocation
        }
      } catch CocoaError.fileReadNoSuchFile {
        continue
      }
      if erase {
        try removeIfPresent(location)
      } else {
        for sidecar in ["sync-state.json", "confirmed-ids.json"] {
          try removeIfPresent(location.appending(path: sidecar))
        }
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
