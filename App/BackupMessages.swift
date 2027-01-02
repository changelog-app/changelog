import Core
import Foundation

enum BackupRefusal {
  case export(Journal)
  case archive(Journal, UUID)
  case restore(Journal)
  case huckleberry(Journal)

  struct Notice {
    let headline: String
    let update: String
    let outcome: String

    var message: String { "\(headline) \(update) \(outcome)" }
  }

  func notice() async -> Notice {
    let entries: NewerEntries
    switch self {
    case .archive(let journal, let id):
      entries = await journal.newerEntriesAfterRefusal(archiveID: id)
    case .export(let journal), .restore(let journal), .huckleberry(let journal):
      entries = await journal.newerEntriesAfterRefusal()
    }
    let headline =
      entries.headline ?? "Part of a removed entry needs a newer version of Changelog."
    return switch self {
    case .export:
      Notice(
        headline: headline, update: "Update the app to export this backup.",
        outcome: "Your entries are still on this iPhone. No file was created.")
    case .archive:
      Notice(
        headline: headline, update: "Update the app to export this archive.",
        outcome: "The archive hasn’t changed.")
    case .restore:
      Notice(
        headline: headline, update: "Update the app to restore this backup.",
        outcome: "Your log hasn’t changed.")
    case .huckleberry:
      Notice(
        headline: headline, update: "Update the app to import these entries.",
        outcome: "Your log hasn’t changed.")
    }
  }
}

enum BackupMessages {
  static let exportNotice = """
    Anyone with this file can read your journal, including notes, entries you removed, and any \
    birth date and sex you saved.
    """

  static func includes(_ values: BirthDetailValues) -> String? {
    values.names.map {
      "This backup includes \($0). Restoring won’t bring back details you removed."
    }
  }
}

enum BackupOperation: String {
  case readJournal = "Reading journal…"
  case prepareShare = "Preparing file…"
  case readFile = "Reading backup…"
  case restore = "Restoring backup…"

  /// How reports name it.
  var step: ReportProblem {
    switch self {
    case .readJournal, .prepareShare: .makeBackup
    case .readFile: .readBackup
    case .restore: .restoreBackup
    }
  }

  var failure: String {
    switch self {
    case .readJournal: "Couldn’t read your journal to make a backup."
    case .prepareShare: "Couldn’t create the backup file. Check the free space on your iPhone."
    case .readFile: "Couldn’t read the file. Check that you can open it in Files."
    case .restore: "Couldn’t save the backup to this iPhone. Your journal hasn’t changed."
    }
  }

  func message(for error: any Error) -> String {
    switch error {
    case BackupError.unsupportedVersion: "This backup needs a newer version of Changelog."
    case BackupError.invalidFile where self == .readFile: "This file isn’t a Changelog backup."
    case JournalError.restoreConflict: "This backup conflicts with your journal. Nothing changed."
    case JournalError.lineTooLong:
      "An event in this backup is too large to restore. Nothing changed."
    case JournalError.corrupted:
      "Changelog couldn’t read the journal on this iPhone. Nothing changed."
    case JournalError.verificationFailed:
      "Changelog couldn’t verify the restored copy. Your original journal hasn’t changed."
    case BackupStoreError.notReady:
      "Return to Today and resolve any unsaved entries, then try again."
    default: failure
    }
  }
}
