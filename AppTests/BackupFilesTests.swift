import Core
import Foundation
import Testing

struct BackupFilesTests {
  @Test func rejectsOversizeCSVFromFiles() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).csv")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(repeating: 0x61, count: HuckleberryCSV.maxBytes + 1).write(to: file)
    await #expect(throws: HuckleberryError.tooLarge) {
      try await BackupFiles.shared.readCSV(file, timeZone: .gmt)
    }
  }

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
    let attributes = try manager.attributesOfItem(atPath: active.url.path)
    let protection = attributes[.protectionKey] as? FileProtectionType
    #if targetEnvironment(simulator)
      if let protection { #expect(protection == FileProtectionType.complete) }
    #else
      #expect(try #require(protection) == FileProtectionType.complete)
    #endif
    await files.remove(active)
    #expect(!manager.fileExists(atPath: active.url.deletingLastPathComponent().path))
  }
}
