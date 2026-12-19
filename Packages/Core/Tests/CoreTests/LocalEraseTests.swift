import Core
import Foundation
import Testing

@MainActor
struct LocalEraseTests {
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
