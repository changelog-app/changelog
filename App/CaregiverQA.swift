#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation

  @MainActor
  enum CaregiverQA {
    private static let defaults = UserDefaults.standard
    private static var scenario: CaregiverScenario?

    enum SharingFixture: String {
      case alone, synced, waiting, offline, failed

      func diagnostics(lastSync: Date) -> SyncDiagnostics {
        let status: SyncStatus =
          switch self {
          case .alone, .synced: .synced
          case .waiting: .waiting
          case .offline, .failed: .failed
          }
        return SyncDiagnostics(
          lastSync: lastSync, pendingCount: status == .synced ? 0 : 2,
          lastErrorCode: self == .offline ? SyncFailure.offline.rawValue : nil, status: status)
      }
    }

    static var sharingFixture: SharingFixture? {
      guard QAHooks.enabled, scenario != nil || QALogReturnFixture.state != nil,
        let name = defaults.string(forKey: "qaSharingStatus")
      else { return nil }
      return SharingFixture(rawValue: name)
    }

    /// The sync server stays down until someone taps Retry.
    static var outage = defaults.bool(forKey: "qaSyncOutage")

    static var syncFailure: URLError? {
      guard outage else { return nil }
      return URLError(
        defaults.bool(forKey: "qaSyncOffline") ? .notConnectedToInternet : .cannotConnectToHost)
    }

    static var fakeScanner: Bool {
      QAHooks.enabled && (scenario != nil || QALogReturnFixture.state != nil)
    }
    static var camera: String? { fakeScanner ? defaults.string(forKey: "qaCamera") : nil }
    static var pollForRemoval: Bool {
      scenario?.joining == true && defaults.bool(forKey: "qaMemberRemoved")
    }
    static var failUpgrade: Bool {
      QAHooks.enabled && scenario != nil && defaults.bool(forKey: "qaUpgradeFailure")
    }

    nonisolated static func interruptUpgrade(_ journal: Journal) async throws -> UUID {
      let legacy =
        #"{"id":"00000000-0000-4000-8100-000000000001","date":25,"kind":{"diaper":{"_0":"wet"}}}"#
      return try await journal.interruptSharingUpgrade(legacy: Data((legacy + "\n").utf8))
    }

    static func client(directory: URL, journal: Journal) -> MembershipClient? {
      if let phone = QALogReturnFixture.client(directory: directory, journal: journal) {
        return phone
      }
      guard QAHooks.enabled,
        let name = defaults.string(forKey: "qaJournal"), UUID(uuidString: name) != nil,
        let role = defaults.string(forKey: "qaCaregivers"), ["owner", "join"].contains(role),
        directory.standardizedFileURL.path
          == FileManager.default.temporaryDirectory.appending(path: "QATour/\(name)")
          .standardizedFileURL.path
      else { return nil }
      if scenario == nil {
        if defaults.bool(forKey: "qaSwitch") { try? leaveOldFile(in: directory) }
        scenario = try? CaregiverScenario(
          directory: directory, journal: journal, joining: role == "join")
      }
      return scenario?.log.client
    }

    /// What an older version kept about its shared log.
    private static func leaveOldFile(in directory: URL) throws {
      let folder = directory.appending(
        path: "CaregiverMembership/\(CaregiverIdentity.project)/real")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data("{}".utf8).write(
        to: folder.appending(path: "\(QAEncryptedLog.local.uuidString).json"))
    }

    static func scan() async throws -> String {
      if let text = try QALogReturnFixture.scan() { return text }
      guard fakeScanner, let scenario else { throw MembershipError.unavailable }
      return try await scenario.scan()
    }
  }

  /// Synthetic peer and optional one-shot failures for the isolated journal.
  @MainActor
  private final class CaregiverScenario {
    let joining: Bool
    let log: QAEncryptedLog
    private let journal: Journal
    private let membership: CaregiverMembershipFile
    /// `-qaInvalidScan YES`: the first code is none. `old`: one of an older version comes before it.
    /// `stranger`: the first is for a new iPhone of someone in a log this account isn't in.
    private var badCodes: [String] =
      switch UserDefaults.standard.string(forKey: "qaInvalidScan") {
      case "old": [String(repeating: "A", count: 32), "not-an-invite"]
      case "YES": ["not-an-invite"]
      case "stranger": [LogKeyCode(key: LogKey()).text]
      default: []
      }
    private var holdPeer = flag("qaHoldPeer")
    private var losesKey = flag("qaKeyLost")
    /// `-qaStoredBox newer|damaged`: someone stores an upload this phone can't read.
    private var storedBox = UserDefaults.standard.string(forKey: "qaStoredBox")
    private var partnerKey: LogKey?
    private let (local, peer) = (QAEncryptedLog.local, QAEncryptedLog.peer)

    private static func flag(_ name: String) -> Bool { UserDefaults.standard.bool(forKey: name) }

    init(directory: URL, journal: Journal, joining: Bool) throws {
      self.journal = journal
      self.joining = joining
      membership = CaregiverMembershipFile(
        directory: directory, project: CaregiverIdentity.project, userID: QAEncryptedLog.local)
      log = try QAEncryptedLog(directory: directory)
      if Self.flag("qaInviteExpires") { log.server.change { $0.inviteSeconds = 2 } }
      log.hook = { [weak self] in try await self?.around($0, answered: $1) }
      log.syncHook = { [weak self] in try await self?.aroundSync($0, answered: $1) }
      guard holdPeer else { return }
      // The UI test posts this after its QR checks. Polls before it never use the invite.
      let release = QAEncryptedLog.signal("qa-peer-join")
      Task { [weak self] in
        for await _ in release { self?.holdPeer = false }
      }
    }

    private func around(_ function: String, answered: Bool) async throws {
      switch (function, answered) {
      case ("start_log", true):
        let seedsPeer = CaregiverQA.sharingFixture.map { $0 != .alone } ?? false
        guard seedsPeer || Self.flag("qaSeedSharingPeer"), let key = try ownKey() else { return }
        try await log.join(peer, log.peerKeys, name: "Sage", log.code(for: key))
      case ("create_invite", true): log.server.change { $0.inviteSeconds = 600 }
      case ("log_people", false): try await letPeerIn()
      case ("uploads", true) where Self.flag("qaInterruptFetch"):
        // The app reads the log before it asks. Only what follows the saved choice breaks.
        guard try membership.readReturn()?.choice != nil else { return }
        throw URLError(.cannotConnectToHost)
      case ("log_status", true) where CaregiverQA.pollForRemoval:
        // Right after a successful read. Only a later check can see the removal.
        guard let id = log.server.state.logs.keys.first,
          let join = log.server.state.caregivers[local],
          try await journal.joinAnswer(
            joinID: join, scope: SyncScope(accountID: local, logID: id))?.completed == true
        else { return }
        log.remove(local, from: id)
      default: break
      }
    }

    private func aroundSync(_ function: String, answered: Bool) async throws {
      guard !answered else { return }
      if let failure = CaregiverQA.syncFailure { throw failure }
      guard function == "my_log_by_nonce" else { return }
      if losesKey {
        losesKey = false
        partnerKey = try ownKey()
        log.phoneKeys.items.withLock { $0 = [:] }
      }
      if let kind = storedBox, let id = log.server.state.logs.keys.first {
        storedBox = nil
        log.server.change { state in
          let time = max(state.now, (state.logs[id]?.uploads.last?.time ?? 0) + 1)
          let box = Data([kind == "newer" ? 2 : 1]) + Data(repeating: 0, count: 60)
          state.logs[id]?.uploads.append(.init(id: UUID(), box: box, time: time))
        }
      }
    }

    private func ownKey() throws -> LogKey? {
      guard let own = log.server.state.logs.values.first(where: { $0.owner == local }) else {
        return nil
      }
      return try log.phoneKeys.keychain.read(for: own.id, check: own.check)
    }

    private func letPeerIn() async throws {
      let state = log.server.state
      guard !joining, !holdPeer, let key = try ownKey(),
        let open = state.invites.first(where: {
          $0.value.consumedBy == nil && $0.value.expires > state.now
        }),
        let invite = LogKeyCode.Invite(serverCode: open.key)
      else { return }
      try await log.join(
        peer, log.peerKeys, name: "Partner", LogKeyCode(key: key, invite: invite))
    }

    func scan() async throws -> String {
      if !badCodes.isEmpty { return badCodes.removeFirst() }
      if let partnerKey { return try log.code(for: partnerKey).text }
      guard joining else { throw MembershipError.unavailable }
      let key = try await log.start(
        by: peer, log.peerKeys, name: "Owner", lines: partnerEntries())
      partnerKey = key
      if Self.flag("qaSameAccount") {
        try await log.join(local, log.peerKeys, name: "Sage", log.code(for: key))
      }
      if Self.flag("qaRealSyncHistory") {
        try await seedEarlierLogHistory()
      } else {
        try await seedHistory()
      }
      return try log.code(for: key).text
    }

    private func seedEarlierLogHistory() async throws {
      let formerEnrollment = UUID()
      let lines = try [3, 5].map { day in
        try QAEncryptedLog.line(
          CareEvent(
            date: QAEncryptedLog.date(day: day), kind: .diaper(.wet), by: formerEnrollment))
      }
      guard try await journal.merge(lines).rejected == 0 else { throw JournalError.corrupted }
    }

    private func seedHistory() async throws {
      let first = try QAEncryptedLog.date(day: 3)
      let lines = try (0..<132).map { index in
        let date = first.addingTimeInterval(Double(index) * 1_320)
        let id = try Self.localEntryID(index)
        return try QAEncryptedLog.line(CareEvent(id: id, date: date, kind: .diaper(.wet)))
      }
      guard try await journal.merge(lines).rejected == 0 else { throw JournalError.corrupted }
    }

    private func partnerEntries() throws -> [[String]] {
      let date = try QAEncryptedLog.date(day: 5)
      let event = CareEvent(
        id: peer, date: date, kind: .note("Sample shared entry"), by: peer)
      var lines = try [QAEncryptedLog.line(event)]
      if Self.flag("qaJoinConflict") {
        // A stop isn't a timeline row. Replacing the first local diaper would drop the count.
        let conflict = try CareEvent(
          id: Self.localEntryID(0), date: date, kind: .pumpStop(startID: peer), by: peer)
        try lines.append(QAEncryptedLog.line(conflict))
      }
      if let details = QAPercentilesFixture.logDetails?.details {
        var waiting = WaitingBirthDetails()
        waiting.birthDate = details.birthDate.map { WaitingDetail(change: $0) }
        waiting.sex = details.sex.map { WaitingDetail(change: $0) }
        try lines.append(BirthDetailsLine.text(for: waiting))
      }
      return lines.map { [$0] }
    }

    private static func localEntryID(_ index: Int) throws -> UUID {
      let suffix = String(format: "%012d", index)
      guard let id = UUID(uuidString: "00000000-0000-4000-8100-\(suffix)") else {
        throw MembershipError.unavailable
      }
      return id
    }
  }

  extension CaregiverFlow {
    func qaSharingStatus(live: PracticeLiveSync) -> SharingStatus? {
      // Keep the real enrollment; stage the transient health states.
      guard liveMembership != nil, sharingPhase == .active,
        let fixture = CaregiverQA.sharingFixture,
        let now = DateComponents(calendar: .current, year: 2026, month: 1, day: 5, hour: 12).date,
        live.diagnostics(for: self)?.lastSync != nil
      else { return nil }
      let diagnostics = fixture.diagnostics(lastSync: now.addingTimeInterval(-86_400))
      return SharingStatus(
        phase: .active, roster: sharingRoster, diagnostics: diagnostics,
        passFailure: fixture == .offline ? .offline : nil, now: now)
    }
  }
#endif
