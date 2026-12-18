import Core
import Foundation

enum CareWidgetFile {
  static let kind = "ChangelogCareTimes"
  private static var container: URL? {
    FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: "group.com.kivarsha.changelog")
  }

  static func read() throws -> WidgetSnapshot? {
    try widgetSnapshot(in: container)
  }

  static func widgetSnapshot(in container: URL?) throws -> WidgetSnapshot? {
    try read(in: container, practice: true) ?? read(in: container)
  }

  static func write(_ snapshot: WidgetSnapshot) throws {
    try write(snapshot, in: container)
  }

  static func erase() throws {
    try erase(in: container)
  }

  static func clearPractice() throws -> Bool {
    try clearPractice(in: container)
  }

  @discardableResult
  static func clearPractice(in container: URL?) throws -> Bool {
    guard let container else { throw CocoaError(.fileWriteNoPermission) }
    do {
      try FileManager.default.removeItem(
        at: directory(in: container).appending(path: "practice.json"))
      return true
    } catch CocoaError.fileNoSuchFile { return false }
  }

  static func writePractice(_ events: [CareEvent]) throws -> Bool {
    try writePractice(events, in: container, now: .now)
  }

  static func writePractice(_ events: [CareEvent], in container: URL?, now: Date) throws -> Bool {
    let previous = try? read(in: container, practice: true)
    let summary = Summary(timeline: Timeline(events: events, now: now))
    if let previous {
      let candidate = WidgetSnapshot(summary: summary, generatedAt: previous.generatedAt)
      if candidate == previous { return false }
    }
    try write(WidgetSnapshot(summary: summary, generatedAt: now), in: container, practice: true)
    return true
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

  static func read(in container: URL?, practice: Bool = false) throws -> WidgetSnapshot? {
    guard let container else { return nil }
    let url = directory(in: container).appending(path: practice ? "practice.json" : "snapshot.json")
    do {
      return try JSONDecoder().decode(WidgetSnapshot.self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  static func write(_ snapshot: WidgetSnapshot, in container: URL?, practice: Bool = false) throws {
    guard let container else { throw CocoaError(.fileWriteNoPermission) }
    var directory = directory(in: container)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
    try JSONEncoder().encode(snapshot).write(
      to: directory.appending(path: practice ? "practice.json" : "snapshot.json"),
      options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}
