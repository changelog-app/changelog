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

struct CaregiverMembershipFile {
  let url: URL

  init(directory: URL, project: String, userID: UUID) {
    let scope = SyncPolicy.realDataEnabled ? "real" : "practice"
    url = directory.appending(
      path: "CaregiverMembership/\(project)/\(scope)/\(userID.uuidString).json")
  }

  func read() throws -> CaregiverMembershipRecord? {
    do {
      let data = try Data(contentsOf: url)
      #if os(iOS)
        // Existing enrollments predate silent push and used complete protection.
        if !SyncPolicy.realDataEnabled {
          let manager = FileManager.default
          let attributes = try manager.attributesOfItem(atPath: url.path)
          if attributes[.protectionKey] as? FileProtectionType == .complete {
            try manager.setAttributes(
              [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
              ofItemAtPath: url.path)
          }
        }
      #endif
      return try JSONDecoder().decode(CaregiverMembershipRecord.self, from: data)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  func write(_ value: CaregiverMembershipRecord) throws {
    var directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    #if os(iOS)
      var attributes = URLResourceValues()
      attributes.isExcludedFromBackup = true
      try directory.setResourceValues(attributes)
    #endif
    let protection: Data.WritingOptions =
      SyncPolicy.realDataEnabled
      ? .completeFileProtection : .completeFileProtectionUntilFirstUserAuthentication
    try JSONEncoder().encode(value).write(to: url, options: [.atomic, protection])
    guard try read() == value else { throw JournalError.verificationFailed }
  }

  func clear() throws { try FileManager.default.removeItem(at: url) }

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
