import Core
import Foundation

struct CaregiverMembershipRecord: Codable, Equatable {
  let logID: UUID
  let joinID: UUID
  var choice: JoinChoice?
  var summary: JoinSummary?
  var completed = false
  var wasOwner: Bool?
}

/// A return the person asked for on this phone. Kept until the log is in the journal.
struct PendingLogReturn: Codable, Equatable {
  let logID: UUID
  /// Known once the server accepted the return.
  var joinID: UUID?
  var choice: JoinChoice?
  var summary: JoinSummary?
}

struct CaregiverMembershipFile {
  let url: URL

  init(directory: URL, project: String, userID: UUID) {
    let scope = SyncPolicy.realDataEnabled ? "real" : "practice"
    url = directory.appending(
      path: "CaregiverMembership/\(project)/\(scope)/\(userID.uuidString).json")
  }

  func read() throws -> CaregiverMembershipRecord? { try read(url) }

  private func read<Value: Decodable>(_ url: URL) throws -> Value? {
    do {
      let data = try Data(contentsOf: url)
      #if os(iOS)
        // Existing enrollments predate silent push and used complete protection.
        let manager = FileManager.default
        let attributes = try manager.attributesOfItem(atPath: url.path)
        if attributes[.protectionKey] as? FileProtectionType == .complete {
          try manager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path)
        }
      #endif
      return try JSONDecoder().decode(Value.self, from: data)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  func write(_ value: CaregiverMembershipRecord) throws { try write(value, to: url) }

  private func write<Value: Codable & Equatable>(_ value: Value, to url: URL) throws {
    var directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    #if os(iOS)
      var attributes = URLResourceValues()
      attributes.isExcludedFromBackup = true
      try directory.setResourceValues(attributes)
    #endif
    try JSONEncoder().encode(value).write(
      to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    guard try read(url) == value else { throw JournalError.verificationFailed }
  }

  func clear() throws { try FileManager.default.removeItem(at: url) }

  private var returnURL: URL { url.deletingPathExtension().appendingPathExtension("return") }

  /// An unreadable one is dropped. The phone then starts over with the offer or the history question.
  func readReturn() throws -> PendingLogReturn? {
    do {
      return try read(returnURL)
    } catch is DecodingError {
      try clearReturn()
      return nil
    }
  }
  func writeReturn(_ value: PendingLogReturn) throws { try write(value, to: returnURL) }
  func clearReturn() throws {
    do {
      try FileManager.default.removeItem(at: returnURL)
    } catch CocoaError.fileNoSuchFile {}
  }

  private var endedURL: URL { url.deletingPathExtension().appendingPathExtension("ended") }

  func hasEnded() throws -> Bool {
    do {
      _ = try Data(contentsOf: endedURL)
      return true
    } catch CocoaError.fileReadNoSuchFile {
      return false
    }
  }

  func markEnded() throws {
    try Data().write(to: endedURL, options: [.atomic, .completeFileProtection])
  }

  func clearEnded() throws {
    if try hasEnded() { try FileManager.default.removeItem(at: endedURL) }
  }
}
