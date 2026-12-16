import Foundation
import Testing

@testable import Core

struct StagedWriteFailure: Error {}

struct StagedWriteTests {
  @Test(arguments: StagedWrite.Stage.allCases)
  func failureAtAnyStageLeavesOldFileOrNone(stage: StagedWrite.Stage) async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let failing = StagedWrite { if $0 == stage { throw StagedWriteFailure() } }
      #expect(throws: StagedWriteFailure.self) {
        try failing.replace(url, with: Data("new\n".utf8))
      }
      #expect(!FileManager.default.fileExists(atPath: url.path))

      let old = Data("old\n".utf8)
      try old.write(to: url)
      #expect(throws: StagedWriteFailure.self) {
        try failing.replace(url, with: Data("new\n".utf8))
      }
      #expect(try Data(contentsOf: url) == old)
      #expect(
        try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["events.jsonl"])
    }
  }

  @Test func swapKeepsOriginalOnlyWhenAsked() async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try StagedWrite().replace(url, with: Data("first\n".utf8))
      try StagedWrite().replace(url, with: Data("second\n".utf8))
      #expect(
        try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["events.jsonl"])
      try StagedWrite().replace(url, with: Data("third\n".utf8), keepingOriginalAs: "kept")
      #expect(try Data(contentsOf: url) == Data("third\n".utf8))
      #expect(
        try Data(contentsOf: directory.appendingPathComponent("kept")) == Data("second\n".utf8))
    }
  }

  @Test func mismatchedReadBackNeverSwaps() async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let old = Data("old\n".utf8)
      try old.write(to: url)
      let tampering = StagedWrite { stage in
        guard stage == .readBack else { return }
        let temp = try #require(
          FileManager.default.contentsOfDirectory(atPath: directory.path).first {
            $0.hasPrefix(StagedWrite.tempPrefix)
          })
        try Data("torn".utf8).write(to: directory.appendingPathComponent(temp))
      }
      #expect(throws: JournalError.verificationFailed) {
        try tampering.replace(url, with: Data("new\n".utf8))
      }
      #expect(try Data(contentsOf: url) == old)
    }
  }
}
