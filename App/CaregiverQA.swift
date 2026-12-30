#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation
  import notify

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

    static var syncFailure: SyncFailure? {
      guard outage else { return nil }
      return defaults.bool(forKey: "qaSyncOffline") ? .offline : .unavailable
    }

    static var fakeScanner: Bool { QAHooks.enabled && scenario?.joining == true }
    static var camera: String? { fakeScanner ? defaults.string(forKey: "qaCamera") : nil }
    static var pollForRemoval: Bool { fakeScanner && defaults.bool(forKey: "qaMemberRemoved") }
    static var failUpgrade: Bool {
      QAHooks.enabled && scenario != nil && defaults.bool(forKey: "qaUpgradeFailure")
    }

    nonisolated static func interruptUpgrade(_ journal: Journal) async throws -> UUID {
      let legacy =
        #"{"id":"00000000-0000-4000-8100-000000000001","date":25,"kind":{"diaper":{"_0":"wet"}}}"#
      return try await journal.interruptSharingUpgrade(legacy: Data((legacy + "\n").utf8))
    }

    static func client(directory: URL, journal: Journal) -> (any MembershipClient)? {
      if let phone = QALogReturnFixture.client(journal: journal) { return phone }
      guard QAHooks.enabled,
        let name = defaults.string(forKey: "qaJournal"), let id = UUID(uuidString: name),
        let role = defaults.string(forKey: "qaCaregivers"), ["owner", "join"].contains(role),
        directory.standardizedFileURL.path
          == FileManager.default.temporaryDirectory.appending(path: "QATour/\(name)")
          .standardizedFileURL.path
      else { return nil }
      if let scenario { return scenario }
      let fake = CaregiverScenario(
        directory: directory, journal: journal, logID: id, joining: role == "join",
        quickExpiry: defaults.bool(forKey: "qaInviteExpires"))
      scenario = fake
      return fake
    }

    static func scan() async throws -> String {
      guard fakeScanner, let scenario else { throw MembershipError.unavailable }
      return try await scenario.scan()
    }
  }

  /// Synthetic peer and optional one-shot transport failure for the isolated journal.
  @MainActor
  private final class CaregiverScenario: MembershipClient {
    let joining: Bool
    private let directory: URL
    private let journal: Journal
    private let logID: UUID
    private struct Guest: Codable {
      let caregiverID: UUID
      let joinID: UUID
    }

    private var guestJoinID = UUID()
    private lazy var hub = InMemoryMembershipHub(
      makeJoinID: { [unowned self] in joining ? guestJoinID : UUID() })
    private let localID = SyncSession.youID
    private let peerID = SyncSession.partnerID
    private var quickExpiry: Bool
    private var invalidScan = UserDefaults.standard.bool(forKey: "qaInvalidScan")
    private var holdPeer = UserDefaults.standard.bool(forKey: "qaHoldPeer")
    private var outstanding: MembershipInvite?
    private var guestLoaded = false
    private var leftoverPractice = UserDefaults.standard.bool(forKey: "qaLeftoverPractice")
    private var removedByPeer = false
    private var exitFailure: AsyncStream<Void>?
    private var guestFile: URL { directory.appending(path: "qa-fake-guest.json") }
    private var phone: any MembershipClient { hub.endpoint(userID: localID) }
    private var peer: any MembershipClient { hub.endpoint(userID: peerID) }
    var userID: UUID? { localID }

    init(directory: URL, journal: Journal, logID: UUID, joining: Bool, quickExpiry: Bool) {
      self.directory = directory
      self.journal = journal
      self.logID = logID
      self.joining = joining
      self.quickExpiry = quickExpiry
      if UserDefaults.standard.bool(forKey: "qaFailFirstExit") {
        exitFailure = AsyncStream { continuation in
          var token: Int32 = 0
          notify_register_dispatch("com.kivarsha.changelog.qa-fail-exit", &token, .main) { _ in
            continuation.yield(())
            continuation.finish()
          }
          let registered = token
          continuation.onTermination = { _ in notify_cancel(registered) }
        }
      }
      if holdPeer { releasePeerOnSignal() }
    }

    // The UI test posts this after its QR checks. Polls before it never redeem the invite.
    private func releasePeerOnSignal() {
      let release = AsyncStream<Void> { continuation in
        var token: Int32 = 0
        notify_register_dispatch("com.kivarsha.changelog.qa-peer-join", &token, .main) { _ in
          continuation.yield(())
          continuation.finish()
        }
        let registered = token
        continuation.onTermination = { _ in notify_cancel(registered) }
      }
      Task { [weak self] in
        for await _ in release { self?.holdPeer = false }
      }
    }

    func pinned(to userID: UUID) throws -> any MembershipClient {
      _ = try phone.pinned(to: userID)
      return self
    }

    func scan() async throws -> String {
      guard joining else { throw MembershipError.unavailable }
      if invalidScan {
        invalidScan = false
        return "not-an-invite"
      }
      guestJoinID = UUID()
      if guestLoaded { return try await peer.createInvite(logID: logID).code }
      try seedPartnerLog()
      if UserDefaults.standard.bool(forKey: "qaSameAccount") {
        let firstCode = try await peer.createInvite(logID: logID).code
        _ = try await phone.acceptInvite(
          code: firstCode, displayName: "Sage", caregiverID: UUID())
      }
      if UserDefaults.standard.bool(forKey: "qaRealSyncHistory") {
        try await seedEarlierLogHistory()
      } else {
        try await seedHistory()
      }
      return try await peer.createInvite(logID: logID).code
    }

    private func seedEarlierLogHistory() async throws {
      let formerEnrollment = UUID()
      let lines = try [3, 5].map { day in
        let date = DateComponents(calendar: .current, year: 2026, month: 1, day: day, hour: 12)
        guard let time = date.date else { throw MembershipError.unavailable }
        return try Self.line(CareEvent(date: time, kind: .diaper(.wet), by: formerEnrollment))
      }
      guard try await journal.merge(lines).rejected == 0 else { throw JournalError.corrupted }
    }

    private func seedHistory() async throws {
      let start = DateComponents(calendar: .current, year: 2026, month: 1, day: 3, hour: 12)
      guard let first = start.date else { throw MembershipError.unavailable }
      let lines = try (0..<132).map { index in
        let date = first.addingTimeInterval(Double(index) * 1_320)
        let id = try Self.localEntryID(index)
        return try Self.line(CareEvent(id: id, date: date, kind: .diaper(.wet)))
      }
      guard try await journal.merge(lines).rejected == 0 else { throw JournalError.corrupted }
    }

    private func seedPartnerLog() throws {
      let day = DateComponents(calendar: .current, year: 2026, month: 1, day: 5, hour: 12)
      guard let date = day.date else { throw MembershipError.unavailable }
      let event = CareEvent(
        id: peerID, date: date,
        kind: .note("Sample shared entry"), by: peerID)
      var lines = try [Self.line(event)]
      if UserDefaults.standard.bool(forKey: "qaJoinConflict") {
        // A stop isn't a timeline row. Replacing the first local diaper would drop the count.
        let conflict = try CareEvent(
          id: Self.localEntryID(0), date: event.date, kind: .pumpStop(startID: peerID), by: peerID)
        try lines.append(Self.line(conflict))
      }
      hub.seed(logID: logID, ownerID: peerID, lines: lines)
    }

    private static func localEntryID(_ index: Int) throws -> UUID {
      let suffix = String(format: "%012d", index)
      guard let id = UUID(uuidString: "00000000-0000-4000-8100-\(suffix)") else {
        throw MembershipError.unavailable
      }
      return id
    }

    private static func line(_ event: CareEvent) throws -> String {
      guard let encoded = String(data: try JSONEncoder().encode(event), encoding: .utf8) else {
        throw JournalError.corrupted
      }
      return encoded
    }

    func accountLogs() async throws -> AccountLogs { AccountLogs(logs: [], wasInLog: false) }

    func returnToLog(logID: UUID, caregiverID: UUID) async throws -> UUID {
      throw MembershipError.forbidden
    }

    func membersOnSeveralDevices(logID: UUID) async throws -> Set<UUID> { [] }

    func createLog(displayName: String, caregiverID: UUID) async throws -> UUID {
      let id = try await phone.createLog(displayName: displayName, caregiverID: caregiverID)
      let seedFixturePeer = CaregiverQA.sharingFixture.map { $0 != .alone } ?? false
      if seedFixturePeer || UserDefaults.standard.bool(forKey: "qaSeedSharingPeer") {
        let code = try await phone.createInvite(logID: id).code
        _ = try await peer.acceptInvite(code: code, displayName: "Sage", caregiverID: peerID)
      }
      return id
    }

    func recoverLog(caregiverID: UUID) async throws -> RecoveredMembership? {
      if joining, !guestLoaded, FileManager.default.fileExists(atPath: guestFile.path) {
        // The hub lives in memory. Recreate the guest the first launch actually accepted.
        // Only synthetic IDs survive; never store the invite.
        let guest = try JSONDecoder().decode(Guest.self, from: Data(contentsOf: guestFile))
        guestJoinID = guest.joinID
        try seedPartnerLog()
        let code = try await peer.createInvite(logID: logID).code
        _ = try await phone.acceptInvite(
          code: code, displayName: "Partner", caregiverID: guest.caregiverID)
        guestLoaded = true
      }
      return try await phone.recoverLog(caregiverID: caregiverID)
    }

    func createInvite(logID: UUID) async throws -> MembershipInvite {
      var invite = try await phone.createInvite(logID: logID)
      if quickExpiry {
        quickExpiry = false
        invite = MembershipInvite(code: invite.code, expiresAt: .now.addingTimeInterval(2))
        hub.seedInvite(code: invite.code, expiresAt: invite.expiresAt, logID: logID)
      }
      outstanding = invite
      // Never render the hub's redeemable code. Only the scripted peer gets it.
      return MembershipInvite(
        code: String(repeating: "DEMO", count: 8), expiresAt: invite.expiresAt)
    }

    func inviteMemberName(code: String) async throws -> String? {
      try await phone.inviteMemberName(code: code)
    }

    func acceptInvite(code: String, displayName: String, caregiverID: UUID) async throws -> UUID {
      let accepted = try await phone.acceptInvite(
        code: code, displayName: displayName, caregiverID: caregiverID)
      let guest = Guest(caregiverID: caregiverID, joinID: guestJoinID)
      try JSONEncoder().encode(guest).write(to: guestFile, options: .atomic)
      guestLoaded = true
      return accepted
    }

    func roster(logID: UUID) async throws -> [RosterEntry] {
      // A held partner waits for the UI test's signal, not a poll count.
      if !holdPeer, let invite = outstanding, invite.expiresAt > .now {
        _ = try await peer.acceptInvite(
          code: invite.code, displayName: "Partner", caregiverID: peerID)
        outstanding = nil
      }
      return try await phone.roster(logID: logID)
    }

    private func waitForExitFailure() async throws {
      guard let failure = exitFailure else { return }
      exitFailure = nil
      for await _ in failure { throw URLError(.networkConnectionLost) }
      throw CancellationError()
    }

    func leave(logID: UUID, joinID: UUID) async throws {
      try await waitForExitFailure()
      try await phone.leave(logID: logID, joinID: joinID)
      try FileManager.default.removeItem(at: guestFile)
    }

    func removeMember(logID: UUID, userID: UUID, joinID: UUID) async throws {
      try await phone.removeMember(logID: logID, userID: userID, joinID: joinID)
    }

    func endSharing(logID: UUID) async throws {
      try await waitForExitFailure()
      try await phone.endSharing(logID: logID)
    }

    func deleteLog(logID: UUID) async throws {
      try await phone.deleteLog(logID: logID)
    }

    func leftoverLogs() async throws -> [LeftoverLog] {
      if leftoverPractice {
        leftoverPractice = false
        hub.seed(logID: UUID(), practice: true, ownerID: localID)
      }
      return try await phone.leftoverLogs()
    }

    func deleteLeftoverLog(logID: UUID) async throws {
      try await phone.deleteLeftoverLog(logID: logID)
    }

    func membership(logID: UUID) async throws -> MembershipStatus {
      let status = try await phone.membership(logID: logID)
      // Revoke immediately after a successful read. Only a later check can see the removal.
      guard CaregiverQA.pollForRemoval, status == .active else { return status }
      let scope = SyncScope(accountID: localID, logID: logID, practice: false)
      let joined = try await journal.joinReceipt(
        logID: logID, joinID: guestJoinID, scope: scope
      )?.completed
      if joined == true, !removedByPeer {
        removedByPeer = true
        try await peer.removeMember(logID: logID, userID: localID, joinID: guestJoinID)
        try FileManager.default.removeItem(at: guestFile)
      }
      return status
    }

    func fetchLines(logID: UUID) async throws -> [String] {
      let lines = try await phone.fetchLines(logID: logID)
      if UserDefaults.standard.bool(forKey: "qaInterruptFetch") {
        throw MembershipError.unavailable
      }
      return lines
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
