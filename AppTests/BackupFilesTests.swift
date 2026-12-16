import Core
import Foundation
import Testing

struct BackupFilesTests {
  @Test func cleansAbandonedExportsButKeepsAnActiveShareReadable() async throws {
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? manager.removeItem(at: directory) }
    let files = BackupFiles(directory: directory)
    let backup = Backup(
      events: [CareEvent(kind: .diaper(.wet))], volumeUnit: .milliliters, growthUnits: .metric)
    let active = try await files.export(backup)
    let abandoned = directory.appending(path: UUID().uuidString)
    try manager.createDirectory(at: abandoned, withIntermediateDirectories: false)
    await files.cleanStaleExports()
    #expect(!manager.fileExists(atPath: abandoned.path))
    let preview = try await files.read(active.url)
    #expect(preview.backup.events == backup.events)
    let protection = try manager.attributesOfItem(atPath: active.url.path)[.protectionKey]
    #if targetEnvironment(simulator)
      if let protection { #expect(protection as? FileProtectionType == .complete) }
    #else
      #expect(protection as? FileProtectionType == .complete)
    #endif
    await files.remove(active)
    #expect(!manager.fileExists(atPath: active.url.deletingLastPathComponent().path))
  }
}
