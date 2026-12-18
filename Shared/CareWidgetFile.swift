import Core
import Foundation

enum CareWidgetFile {
  enum Mode: String, Codable { case real, practice }

  static let kind = "ChangelogCareTimes"
  static let todayURL = URL(string: "changelog://today")!
  private static var container: URL? {
    FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: "group.com.kivarsha.changelog")
  }

  static var hasContainer: Bool { container != nil }

  static func read() throws -> WidgetSnapshot? {
    try selectedSnapshot(in: container)
  }

  static func selectedSnapshot(
    in container: URL?, readReal: (URL?) throws -> WidgetSnapshot? = read(in:)
  ) throws -> WidgetSnapshot? {
    guard let container else { return nil }
    let url = modeURL(in: container)
    let mode: Mode
    do {
      mode = try JSONDecoder().decode(Mode.self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      // Older installs have a snapshot but no mode directory until the first app launch.
      do {
        _ = try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)
      } catch CocoaError.fileReadNoSuchFile {
        return try readReal(container)
      }
      return nil
    }
    switch mode {
    case .real: return try readReal(container)
    case .practice:
      return WidgetSnapshot(summary: Summary(events: []), generatedAt: .now, practice: true)
    }
  }

  // Keep the selection across snapshot erasure and real-journal shortcut writes.
  private static func modeURL(in container: URL) -> URL {
    container.appending(path: "Library/Application Support/WidgetMode/mode.json")
  }

  static func select(_ mode: Mode, reload: () -> Void) throws {
    try select(mode, in: container, reload: reload)
  }

  static func select(_ mode: Mode, in container: URL?, reload: () -> Void) throws {
    guard let container else { throw CocoaError(.fileWriteNoPermission) }
    let url = modeURL(in: container)
    let data = try JSONEncoder().encode(mode)
    if (try? Data(contentsOf: url)) == data { return }
    try prepareDirectory(url.deletingLastPathComponent())
    try data.write(
      to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    reload()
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
    let directory = directory(in: container)
    try prepareDirectory(directory)
    try JSONEncoder().encode(snapshot).write(
      to: directory.appending(path: "snapshot.json"),
      options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  private static func prepareDirectory(_ url: URL) throws {
    var directory = url
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
  }
}
