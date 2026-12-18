import Core
import Foundation
import Synchronization

struct BackupPreview: Sendable {
  let backup: Backup
  let first: Date?
  let last: Date?

  init(_ backup: Backup) {
    self.backup = backup
    first = backup.firstDate
    last = backup.lastDate
  }
}

struct BackupExport: Identifiable, Sendable {
  let id: UUID
  let url: URL
}

actor BackupFiles {
  private final class CoordinatedRead<Value: Sendable>: Sendable {
    let result = Mutex<Result<Value, any Error>?>(nil)
  }

  static let shared = BackupFiles()
  private let directory: URL
  private var active: Set<UUID> = []

  init(
    directory: URL = FileManager.default.temporaryDirectory.appending(
      path: "ChangelogBackupExports", directoryHint: .isDirectory)
  ) {
    self.directory = directory
  }

  func preview(_ backup: Backup) -> BackupPreview { BackupPreview(backup) }

  func eraseExports() throws {
    try LocalErase.remove(directory)
    active.removeAll()
  }

  func cleanStaleExports() {
    guard
      let items = try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil)
    else { return }
    for item in items {
      if let id = UUID(uuidString: item.lastPathComponent), !active.contains(id) {
        try? FileManager.default.removeItem(at: item)
      }
    }
  }

  func export(_ backup: Backup) throws -> BackupExport {
    cleanStaleExports()
    let id = UUID()
    let folder = directory.appending(path: id.uuidString, directoryHint: .isDirectory)
    let file = folder.appending(path: "Changelog backup.json")
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true,
        attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
      try backup.encoded().write(to: file, options: [.atomic, .completeFileProtection])
      active.insert(id)
      return BackupExport(id: id, url: file)
    } catch {
      try? FileManager.default.removeItem(at: folder)
      throw error
    }
  }

  func remove(_ export: BackupExport) {
    guard active.remove(export.id) != nil else { return }
    try? FileManager.default.removeItem(at: directory.appending(path: export.id.uuidString))
  }

  func read(_ url: URL) throws -> BackupPreview {
    try coordinatedRead(url) { try BackupPreview(Backup.decode(Data(contentsOf: $0))) }
  }

  func readCSV(_ url: URL, timeZone: TimeZone) throws -> HuckleberryFile {
    let data: Data = try coordinatedRead(url) { file in
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      var data = Data()
      while true {
        let remaining = HuckleberryCSV.maxBytes - data.count
        let size = min(64 * 1024, remaining + 1)
        guard let chunk = try handle.read(upToCount: size), !chunk.isEmpty else { return data }
        guard chunk.count <= remaining else { throw HuckleberryError.tooLarge }
        data.append(chunk)
      }
    }
    return try HuckleberryCSV.parse(data, timeZone: timeZone)
  }

  private func coordinatedRead<Value: Sendable>(
    _ url: URL, transform: @escaping @Sendable (URL) throws -> Value
  ) throws -> Value {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    var error: NSError?
    let read = CoordinatedRead<Value>()
    let coordinator = NSFileCoordinator(filePresenter: nil)
    coordinator.coordinate(readingItemAt: url, options: [], error: &error) { @Sendable file in
      let result = Result { try transform(file) }
      read.result.withLock { $0 = result }
    }
    if let error { throw error }
    guard let result = read.result.withLock({ $0 }) else { throw CocoaError(.fileReadUnknown) }
    return try result.get()
  }

  #if DEBUG && targetEnvironment(simulator)
    func readFixtureCSV(_ data: Data, timeZone: TimeZone) throws -> HuckleberryFile {
      let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).csv")
      defer { try? FileManager.default.removeItem(at: file) }
      try data.write(to: file, options: [.atomic, .completeFileProtection])
      return try readCSV(file, timeZone: timeZone)
    }

    func fixturePreview(_ fixture: Backup) throws -> BackupPreview {
      let file = try export(fixture)
      defer { remove(file) }
      return try read(file.url)
    }
  #endif
}
