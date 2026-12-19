import Core
import Foundation

enum CareWidgetFile {
  enum Mode: String, Codable { case real, practice, membershipPractice }

  private static let selectionLock = NSLock()
  static let kind = "ChangelogCareTimes"
  static let todayURL = URL(string: "changelog://today")!
  private static var container: URL? {
    FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: "group.com.kivarsha.changelog")
  }

  static var hasContainer: Bool { container != nil }
  static var storeURL: URL? { container.map(directory(in:)) }

  static func read() throws -> WidgetSnapshot? {
    try selectedSnapshot(in: container)
  }

  static func selectedSnapshot(
    in container: URL?, readReal: (URL?) throws -> WidgetSnapshot? = read(in:)
  ) throws -> WidgetSnapshot? {
    guard let container else { throw CocoaError(.fileReadNoPermission) }
    guard let mode = try readMode(in: container) else { return nil }
    switch mode {
    case .real: return try readReal(container)
    case .practice:
      return WidgetSnapshot(summary: Summary(events: []), generatedAt: .now, practice: true)
    case .membershipPractice:
      let saved = try read(in: container, practice: true)
      return WidgetSnapshot(
        practiceRunningFeedStart: saved?.runningFeedStart, lastFeedStart: saved?.lastFeedStart,
        lastDiaper: saved?.lastDiaper, generatedAt: saved?.generatedAt ?? .now)
    }
  }

  // Keep the selection across snapshot erasure and real-journal shortcut writes.
  private static func modeURL(in container: URL) -> URL {
    container.appending(path: "Library/Application Support/WidgetMode/mode.json")
  }

  private static func readMode(in container: URL) throws -> Mode? {
    do {
      return try JSONDecoder().decode(Mode.self, from: Data(contentsOf: modeURL(in: container)))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  @concurrent static func select(_ mode: Mode, reload: @Sendable () -> Void) async throws {
    try select(mode, in: container, reload: reload)
  }

  static func selectForPublication(_ mode: Mode, normalLaunch: Bool = false) throws -> Bool {
    try selectForPublication(mode, in: container, normalLaunch: normalLaunch)
  }

  static func select(_ mode: Mode, in container: URL?, reload: () -> Void) throws {
    if try selectForPublication(mode, in: container, normalLaunch: true) { reload() }
  }

  static func selectForPublication(
    _ mode: Mode, in container: URL?, normalLaunch: Bool = false
  ) throws -> Bool {
    guard let container else { throw CocoaError(.fileWriteNoPermission) }
    // A cold wake cannot undo a concurrent explicit demo selection.
    return try selectionLock.withLock {
      let previous: Mode?
      do {
        previous = try readMode(in: container)
      } catch is DecodingError where normalLaunch {
        previous = nil
      }
      if !normalLaunch && (previous == nil || previous == .practice || mode == .practice) {
        return false
      }
      guard mode != previous else { return false }
      let url = modeURL(in: container)
      try prepareDirectory(url.deletingLastPathComponent())
      try JSONEncoder().encode(mode).write(
        to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      return true
    }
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
      let candidate = WidgetSnapshot(practiceSummary: summary, generatedAt: previous.generatedAt)
      if candidate == previous { return false }
    }
    try write(
      WidgetSnapshot(practiceSummary: summary, generatedAt: now), in: container,
      filename: "practice.json")
    return true
  }

  static func erase(in container: URL?) throws {
    guard let container else { throw CocoaError(.fileWriteNoPermission) }
    try LocalErase.remove(directory(in: container))
  }

  private static func directory(in container: URL) -> URL {
    container.appending(
      path: "Library/Application Support/WidgetSnapshot", directoryHint: .isDirectory)
  }

  static func read(in container: URL?) throws -> WidgetSnapshot? {
    try read(in: container, practice: false)
  }

  static func read(in container: URL?, practice: Bool) throws -> WidgetSnapshot? {
    guard let container else { return nil }
    let url = directory(in: container).appending(path: practice ? "practice.json" : "snapshot.json")
    do {
      return try JSONDecoder().decode(WidgetSnapshot.self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  static func write(_ snapshot: WidgetSnapshot, in container: URL?) throws {
    try write(snapshot, in: container, filename: "snapshot.json")
  }

  private static func write(
    _ snapshot: WidgetSnapshot, in container: URL?, filename: String
  ) throws {
    guard let container else { throw CocoaError(.fileWriteNoPermission) }
    let directory = directory(in: container)
    try prepareDirectory(directory)
    try JSONEncoder().encode(snapshot).write(
      to: directory.appending(path: filename),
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
