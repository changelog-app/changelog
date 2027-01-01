import Core
import Foundation

/// Texts of sharing that the tests compare word for word with ADR 0028. No views here: the unit
/// tests compile this file.
enum SharingTexts {
  static let needsKeyTitle = "Your log is encrypted, and its key isn’t on this iPhone yet."
  static let needsKeyDetail =
    "Scan a code from another iPhone in the log. "
    + "With iCloud Keychain on, the key can also come by itself."
  static let create =
    "Only iPhones in this log can read it. A new iPhone gets the key from another iPhone in "
    + "the log. If every iPhone with this log and every backup is gone, nobody can get it back."
  static let endStops = "Every iPhone stops syncing and keeps its entries."
  static let endDeletes = "The copy on the server is deleted and can’t be brought back."
  static let endUnsent = "Entries another iPhone hasn’t sent yet stay on that iPhone."
  static let end = [endStops, endDeletes, endUnsent].joined(separator: " ")
}

extension SharingStatus {
  var lines: [String] {
    guard showsProblem else { return [] }
    if phase == .redeemedUnresolved { return ["You joined. Sync hasn’t started."] }
    return (lastSuccess.map { ["Last synced: \($0)"] } ?? []) + details
  }

  var settingsSubtitle: String { ([value] + lines).joined(separator: "\n") }

  var spokenValue: String { ([value] + lines).joined(separator: ". ") }
}
