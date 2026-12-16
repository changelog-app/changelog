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
  private final class CoordinatedRead: Sendable {
    let result = Mutex<Result<BackupPreview, any Error>?>(nil)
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
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    var error: NSError?
    let read = CoordinatedRead()
    let coordinator = NSFileCoordinator(filePresenter: nil)
    coordinator.coordinate(readingItemAt: url, options: [], error: &error) { @Sendable file in
      let result = Result { try BackupPreview(Backup.decode(Data(contentsOf: file))) }
      read.result.withLock { $0 = result }
    }
    if let error { throw error }
    guard let result = read.result.withLock({ $0 }) else { throw CocoaError(.fileReadUnknown) }
    return try result.get()
  }

  #if DEBUG && targetEnvironment(simulator)
    func fixturePreview(_ fixture: Backup) throws -> BackupPreview {
      let file = try export(fixture)
      defer { remove(file) }
      return try read(file.url)
    }
  #endif
}
