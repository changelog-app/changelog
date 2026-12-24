import Foundation
import Testing

@testable import Core

struct DemoModeProjectionTests {
  @Test func missingProjectionMeansLegacyRealOnlyWithNoModeDirectory() async throws {
    try await withJournalFile { url in
      let group = url.deletingLastPathComponent().appendingPathComponent("Group")
      let legacy = try DemoModeProjection.read(in: group)
      guard case .real = legacy else {
        Issue.record("Legacy mode was not real")
        return
      }
      #expect(try DemoModeProjection.read(in: group) == legacy)
      let mode = group.appendingPathComponent("DemoMode")
      try FileManager.default.createDirectory(at: mode, withIntermediateDirectories: true)
      #expect(throws: (any Error).self) { try DemoModeProjection.read(in: group) }
    }
  }

  @Test(arguments: [false, true])
  func linkedProjectionIsNeverRead(linkDirectory: Bool) async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      let group = directory.appendingPathComponent("Group")
      let mode = group.appendingPathComponent("DemoMode")
      let target = directory.appendingPathComponent("Target")
      try DemoModeProjection.unavailable.write(in: target)
      let targetMode = target.appendingPathComponent("DemoMode")
      try FileManager.default.createDirectory(
        at: linkDirectory ? group : mode, withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(
        at: linkDirectory ? mode : mode.appendingPathComponent("mode.json"),
        withDestinationURL:
          linkDirectory ? targetMode : targetMode.appendingPathComponent("mode.json"))
      #expect(throws: JournalError.invalidLocation) { try DemoModeProjection.read(in: group) }
    }
  }
}
