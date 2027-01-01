#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation

  /// `-qaLogReturn offer|several|locked|twoLocked`: a signed-in caregiver on a phone the server doesn't
  /// know. With `several`, the reply waits for the UI test's signal, then the connection drops. With
  /// `locked`, the log’s key isn’t here, and the first code scanned is of another log. `twoLocked`
  /// has two such logs. For both, `qa-key-arrives` brings the key as if from iCloud.
  @MainActor
  enum QALogReturnFixture {
    enum State: String { case offer, several, locked, twoLocked }

    static let state =
      QAHooks.enabled
      ? UserDefaults.standard.string(forKey: "qaLogReturn").flatMap(State.init(rawValue:)) : nil
    private static var phone: ReturnPhone?

    static func client(directory: URL, journal: Journal) -> MembershipClient? {
      guard let state else { return nil }
      if phone == nil { phone = try? ReturnPhone(state, directory: directory, journal: journal) }
      return phone?.log.client
    }

    static func scan() throws -> String? { phone?.scan() }
  }

  @MainActor
  private final class ReturnPhone {
    let log: QAEncryptedLog
    private let state: QALogReturnFixture.State
    private let journal: Journal
    private var key: LogKey?
    private var scansOther: Bool
    private var seeding: Task<Void, any Error>?

    init(_ state: QALogReturnFixture.State, directory: URL, journal: Journal) throws {
      self.state = state
      self.journal = journal
      scansOther = state == .locked || state == .twoLocked
      log = try QAEncryptedLog(directory: directory)
      log.server.change { $0.onSeveralDevices = [QAEncryptedLog.local] }
      if scansOther {
        let arrival = QAEncryptedLog.signal("qa-key-arrives")
        Task { [weak self] in
          for await _ in arrival {
            guard let self, let key else { return }
            try? log.phoneKeys.keychain.save(key)
          }
        }
      }
      let drop = state == .several ? QAEncryptedLog.signal("qa-drop-return") : nil
      log.hook = { [weak self] function, answered in
        guard let self, !answered else { return }
        try await seed()
        if function == "return_to_log", let drop {
          for await _ in drop {}
          throw URLError(.notConnectedToInternet)
        }
      }
    }

    func scan() -> String? {
      guard let key else { return nil }
      guard !scansOther else {
        scansOther = false
        return LogKeyCode(key: LogKey()).text
      }
      return LogKeyCode(key: key).text
    }

    private func seed() async throws {
      let task = seeding ?? Task { try await addLogs() }
      seeding = task
      try await task.value
    }

    private func addLogs() async throws {
      // A later launch finds the log on the server.
      guard log.server.state.logs.isEmpty else { return }
      let keys = state == .locked || state == .twoLocked ? log.peerKeys : log.phoneKeys
      let (local, peer) = (QAEncryptedLog.local, QAEncryptedLog.peer)
      func line(_ day: Int, by author: UUID? = nil) throws -> String {
        try QAEncryptedLog.line(
          CareEvent(date: QAEncryptedLog.date(day: day), kind: .diaper(.wet), by: author))
      }
      let first = try await log.start(
        by: peer, log.peerKeys, name: "Robin", lines: [[line(4, by: peer)]],
        on: QAEncryptedLog.date(day: 3))
      key = first
      try await log.join(local, keys, name: "Sage", log.code(for: first))
      if state == .offer {
        guard try await journal.merge([line(3), line(5)]).rejected == 0 else {
          throw JournalError.corrupted
        }
      } else if state != .locked {
        let second = try await log.start(
          by: UUID(), log.peerKeys, name: "Sage", on: QAEncryptedLog.date(day: 1))
        try await log.join(local, keys, name: "Sage", log.code(for: second))
        try await log.join(UUID(), log.peerKeys, name: "Partner", log.code(for: second))
      }
    }
  }
#endif
