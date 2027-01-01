import Core
import Foundation

/// Texts of sharing that the tests compare word for word with ADR 0028. No views here: the unit
/// tests compile this file.
enum SharingTexts {
  static let needsKeyTitle = "Your log is encrypted, and its key isn’t on this iPhone yet."
  static let needsKeyDetail =
    "Scan a code from another iPhone in the log. "
    + "With iCloud Keychain on, the key can also come by itself."
  static let iCloudKeychain =
    "You can turn on iCloud Keychain in Settings › your name › iCloud › Passwords."
  static let codeForPhone = "Only works for someone who’s already in this log."
  static let codeWithoutInvite =
    "This code only works for someone who’s already in the log. Ask the log’s owner for an invite."
  static let keyUnreadable =
    "This iPhone can’t read its keys right now. Nothing changed. Try again."
  static let keyUnreadableTitle = "This iPhone can’t read the key to your log right now."
  static let keyUnreadableDetail = "Changelog looks again while this page is open."

  static func otherCaregivers(_ count: Int) -> String {
    switch count {
    case 0: "No other caregiver is in this log."
    case 1: "1 other caregiver is in this log."
    default: "\(count) other caregivers are in this log."
    }
  }
  static let noOtherPhone =
    "No other iPhone with this log? Then nobody can read it, and the key can’t be replaced."
  static let giveUp = "Start a new shared log"
  static let giveUpOwner =
    "This ends the old log for everyone. Its copy on the server is deleted for good. Every iPhone "
    + "keeps its entries. If the key turns up later, it can’t bring the log back."
  static let giveUpPartner =
    "You leave the old log. It stays for the others, and you need a new invite to come back. "
    + "Your entries stay on this iPhone."
  static let giveUpFailed =
    "Couldn’t check your log, so nothing changed. Try again when you’re online."
  static let giveUpUnsure =
    "Couldn’t find out whether the old log is gone. Try again when you’re online."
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
