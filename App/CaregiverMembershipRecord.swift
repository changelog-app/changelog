import Core
import Foundation

struct CaregiverMembershipRecord: Codable, Equatable {
  let logID: UUID
  let joinID: UUID
  /// The log's value for its key. Never the key itself.
  let keyCheck: Data
  var choice: JoinChoice?
  var summary: JoinSummary?
  var completed = false
  var wasOwner: Bool?
}

/// A log on its way to this phone, started, joined or used again. Kept until it's in the journal.
struct PendingLogReturn: Codable, Equatable {
  let logID: UUID
  let keyCheck: Data
  /// Known once the server accepted the return.
  var joinID: UUID?
  var choice: JoinChoice?
  var summary: JoinSummary?
  /// By starting or joining, not by signing in. Then the question is about every entry here.
  var byCode: Bool?
  /// This phone started the log. That was the answer: everything here goes there.
  var created: Bool?
}

/// Sharing from before logs were encrypted ends on this phone, once. Any step can run again.
enum SharingSwitch: String, Codable {
  case cleaning
  /// Done, and nobody has read about it yet.
  case cleaned
  case told
}

struct CaregiverMembershipFile {
  let url: URL

  /// Where older versions kept it. They never look at the new place.
  private let old: URL

  init(directory: URL, project: String, userID: UUID) {
    let folder = directory.appending(path: "CaregiverMembership/\(project)")
    url = folder.appending(path: "encrypted/\(userID.uuidString).json")
    old = folder.appending(path: "real/\(userID.uuidString).json")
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
  func clearReturn() throws { try Self.remove(returnURL) }

  private var switchURL: URL { url.deletingPathExtension().appendingPathExtension("switch") }

  func readSwitch() throws -> SharingSwitch? { try read(switchURL) }
  func writeSwitch(_ value: SharingSwitch) throws { try write(value, to: switchURL) }
  func clearSwitch() throws { try Self.remove(switchURL) }

  private var oldFiles: [URL] {
    let base = old.deletingPathExtension()
    return ["json", "return", "ended"].map { base.appendingPathExtension($0) }
  }

  var hasOldFiles: Bool {
    oldFiles.contains { FileManager.default.fileExists(atPath: $0.path) }
  }

  func removeOldFiles() throws { for file in oldFiles { try Self.remove(file) } }

  private static func remove(_ url: URL) throws {
    do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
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
    try FileManager.default.createDirectory(
      at: endedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: endedURL, options: [.atomic, .completeFileProtection])
  }

  func clearEnded() throws {
    if try hasEnded() { try FileManager.default.removeItem(at: endedURL) }
  }
}
