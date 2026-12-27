import ActivityKit
import Core
import Foundation

struct FeedTimerAttributes: ActivityAttributes {
  let sessionID: String
  let byID: String

  struct ContentState: Codable, Hashable {
    let startedAtMs: Int
    let endedAtMs: Int?
    /// Nursing only. Local content: never in the kind cache or a push.
    var side: Side?
  }
}

enum FeedTimerKind: String, Sendable {
  case nursing, pumping
}

enum FeedTimerKindCache {
  // Keep the cache inside the verified widget erase boundary.
  static var directory: URL? { CareWidgetFile.storeURL?.appending(path: "TimerKinds") }

  private static func file(for identifier: String, in directory: URL?) throws -> URL {
    guard let directory else { throw CocoaError(.fileWriteNoPermission) }
    guard let uuid = UUID(uuidString: identifier) else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    return directory.appending(path: uuid.uuidString.lowercased())
  }

  static func resolve(identifier: String, in directory: URL? = directory) -> FeedTimerKind? {
    guard let raw = try? String(contentsOf: file(for: identifier, in: directory), encoding: .utf8)
    else {
      return nil
    }
    return FeedTimerKind(rawValue: raw)
  }

  static func store(
    _ kind: FeedTimerKind, for identifier: String, in directory: URL? = directory
  ) throws {
    let url = try file(for: identifier, in: directory)
    var parent = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try parent.setResourceValues(values)
    try Data(kind.rawValue.utf8).write(
      to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  static func remove(for identifier: String, in directory: URL? = directory) throws {
    try LocalErase.remove(file(for: identifier, in: directory))
  }

  static func removeClosed(_ ids: Set<UUID>, in directory: URL? = directory) throws {
    guard !ids.isEmpty else { return }
    guard let directory else { throw CocoaError(.fileWriteNoPermission) }
    let files: [URL]
    do {
      files = try FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.isRegularFileKey])
    } catch CocoaError.fileReadNoSuchFile {
      return
    }
    for file in files {
      guard let id = UUID(uuidString: file.lastPathComponent), ids.contains(id),
        try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
      else { continue }
      try LocalErase.remove(file)
    }
  }

  static func erase(in directory: URL? = directory) throws {
    guard let directory else { throw CocoaError(.fileWriteNoPermission) }
    try LocalErase.remove(directory)
  }
}
