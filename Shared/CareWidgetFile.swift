import Core
import Foundation

enum CareWidgetFile {
  static let kind = "ChangelogCareTimes"
  static let todayURL = URL(string: "changelog://today")!
  private static var container: URL? {
    FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: "group.com.kivarsha.changelog")
  }

  static func read() throws -> WidgetSnapshot? {
    try read(in: container)
  }

  static func write(_ snapshot: WidgetSnapshot) throws {
    try write(snapshot, in: container)
  }

  static func erase() throws {
    try erase(in: container)
  }

  static func erase(in container: URL?) throws {
    guard let container else { throw CocoaError(.fileWriteNoPermission) }
    do {
      try FileManager.default.removeItem(at: directory(in: container))
    } catch CocoaError.fileNoSuchFile {
      return
    }
  }

  private static func directory(in container: URL) -> URL {
    container.appending(
      path: "Library/Application Support/WidgetSnapshot", directoryHint: .isDirectory)
  }

  static func read(in container: URL?) throws -> WidgetSnapshot? {
    guard let container else { return nil }
    let url = directory(in: container).appending(path: "snapshot.json")
    do {
      return try JSONDecoder().decode(WidgetSnapshot.self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  static func write(_ snapshot: WidgetSnapshot, in container: URL?) throws {
    guard let container else { throw CocoaError(.fileWriteNoPermission) }
    var directory = directory(in: container)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
    try JSONEncoder().encode(snapshot).write(
      to: directory.appending(path: "snapshot.json"),
      options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}
