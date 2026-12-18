import Core
import Foundation

struct CaregiverMembershipRecord: Codable, Equatable {
  let logID: UUID
  let joinID: UUID
  var choice: JoinChoice?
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
      return try JSONDecoder().decode(CaregiverMembershipRecord.self, from: Data(contentsOf: url))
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
    try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtection])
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
