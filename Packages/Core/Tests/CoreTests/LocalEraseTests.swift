import Core
import Foundation
import Testing

@MainActor
struct LocalEraseTests {
  @Test func backgroundWakeKeepsOnlyOpenTimersWithoutRecreatingJournal() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let start = CareEvent(kind: .nursingStart(side: nil))
    try await journal.append(start)
    #expect(try await journal.openTimerIDs() == [start.id])
    try await journal.append(CareEvent(kind: .nursingStop(startID: start.id)))
    #expect(try await journal.openTimerIDs().isEmpty)
    try LocalErase.remove(folder)
    #expect(try await journal.openTimerIDs().isEmpty)
    try LocalErase.verifyAbsent([folder])
  }

  enum Failure: CaseIterable { case none, credentialsRetained, storeRetained, sessionRestored }

  @Test(arguments: Failure.allCases)
  func eraseStopsAtFirstUnverifiedStep(_ failure: Failure) async throws {
    var steps = [String]()
    var writerRunning = true
    var sessionPresent = true
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data().write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    func erase() async throws {
      try await LocalErase(storeURLs: [url]).run(
        stopSync: { steps.append("stop") },
        drainWrites: {
          steps.append("drain")
          writerRunning = false
        },
        eraseCredentials: {
          #expect(!writerRunning)
          steps.append("credentials")
          sessionPresent = failure == .credentialsRetained
        },
        verifyCredentials: {
          steps.append("verify session")
          guard !sessionPresent else { throw JournalError.verificationFailed }
        },
        eraseStores: {
          steps.append("stores")
          if failure != .storeRetained { try FileManager.default.removeItem(at: url) }
          sessionPresent = failure == .sessionRestored
        })
    }

    if failure == .none {
      try await erase()
    } else {
      await #expect(throws: JournalError.verificationFailed) { try await erase() }
    }
    let beforeStores = ["stop", "drain", "credentials", "verify session"]
    switch failure {
    case .credentialsRetained: #expect(steps == beforeStores)
    case .storeRetained: #expect(steps == beforeStores + ["stores"])
    case .sessionRestored, .none: #expect(steps == beforeStores + ["stores", "verify session"])
    }
  }
}
