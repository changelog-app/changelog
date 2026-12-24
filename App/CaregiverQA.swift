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

      var diagnostics: SyncDiagnostics {
        let last = DateComponents(calendar: .current, year: 2026, month: 1, day: 4, hour: 11).date
        switch self {
        case .alone, .synced:
          return SyncDiagnostics(lastSync: last, status: .synced)
        case .waiting:
          return SyncDiagnostics()
        case .offline:
          return SyncDiagnostics(
            lastSync: last, pendingCount: 2, lastErrorCode: SyncFailure.offline.rawValue,
            status: .failed)
        case .failed:
          return SyncDiagnostics(lastSync: last, status: .failed)
        }
      }
    }

    static var sharingFixture: SharingFixture? {
      guard QAHooks.enabled, scenario?.joining == SyncPolicy.realDataEnabled,
        let name = defaults.string(forKey: "qaSharingStatus")
      else { return nil }
      return SharingFixture(rawValue: name)
    }

    // Launch: remove (sync-design §15).
    static func outageJournal(
      flow: CaregiverFlow, member: CaregiverFlow.LiveMembership
    ) -> Journal? {
      guard QAHooks.enabled, !SyncPolicy.realDataEnabled, let scenario,
        defaults.bool(forKey: "qaSyncOutage"), let journal = try? flow.practiceJournal(for: member)
      else { return nil }
      return defaults.bool(forKey: "qaEmptyPracticeJournal")
        ? scenario.emptyPracticeJournal : journal
    }

    // The fixture journal never reaches ActivityKit. Tours choose the timer result it reports.
    static var practiceTimer: FeedTimers.StartResult? {
      guard QAHooks.enabled else { return nil }
      switch defaults.string(forKey: "qaPracticeTimer") {
      case "started": return .started
      case "disabled": return .disabled
      default: return nil
      }
    }

    static var fakeScanner: Bool { QAHooks.enabled && scenario?.joining == true }
    static var camera: String? { fakeScanner ? defaults.string(forKey: "qaCamera") : nil }
    static var pollForRemoval: Bool { fakeScanner && defaults.bool(forKey: "qaMemberRemoved") }
    static var failUpgrade: Bool {
      QAHooks.enabled && scenario != nil && defaults.bool(forKey: "qaUpgradeFailure")
    }

    nonisolated static func interruptUpgrade(_ journal: Journal) async throws -> UUID {
      let legacy =
        #"{"id":"00000000-0000-4000-8100-000000000001","date":25,"kind":{"pumpStart":{}}}"#
      return try await journal.interruptPracticeUpgrade(legacy: Data((legacy + "\n").utf8))
    }

    static func client(directory: URL, journal: Journal) -> (any MembershipClient)? {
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
    private var realHistorySeeded = false
    private var removedByPeer = false
    private var exitFailure: AsyncStream<Void>?
    private var guestFile: URL { directory.appending(path: "qa-fake-guest.json") }
    private var practice: Bool { !SyncPolicy.realDataEnabled }
    private var phone: any MembershipClient { hub.endpoint(userID: localID, practice: practice) }
    private var peer: any MembershipClient { hub.endpoint(userID: peerID, practice: practice) }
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
      if practice {
        try await seedPracticeHistory()
      } else if !realHistorySeeded, UserDefaults.standard.bool(forKey: "qaRealSyncHistory") {
        try await seedRealHistory()
        realHistorySeeded = true
      }
      return try await peer.createInvite(logID: logID).code
    }

    private func seedRealHistory() async throws {
      let formerEnrollment = UUID()
      let lines = try [3, 5].map { day in
        let date = DateComponents(calendar: .current, year: 2026, month: 1, day: day, hour: 12)
        guard let time = date.date else { throw MembershipError.unavailable }
        return try Self.line(CareEvent(date: time, kind: .diaper(.wet), by: formerEnrollment))
      }
      guard try await journal.merge(lines).rejected == 0 else { throw JournalError.corrupted }
    }

    private func seedPracticeHistory() async throws {
      let journal = try selectedJournal()
      let start = DateComponents(calendar: .current, year: 2026, month: 1, day: 3, hour: 12)
      guard let first = start.date else { throw MembershipError.unavailable }
      let lines = try (0..<132).map { index in
        let date = first.addingTimeInterval(Double(index) * 1_320)
        let id = try Self.localEntryID(index)
        return try Self.line(CareEvent(id: id, date: date, kind: .diaper(.wet)))
      }
      guard try await journal.merge(lines).rejected == 0 else { throw JournalError.corrupted }
    }

    private func selectedJournal() throws -> Journal {
      try SharingJournal.select(directory: directory, realJournal: journal)
    }

    var emptyPracticeJournal: Journal {
      Journal(url: directory.appending(path: "empty-practice.jsonl"))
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
      hub.seed(logID: logID, practice: practice, ownerID: peerID, lines: lines)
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

    func createLog(displayName: String, caregiverID: UUID) async throws -> UUID {
      let id = try await phone.createLog(displayName: displayName, caregiverID: caregiverID)
      if let fixture = CaregiverQA.sharingFixture, fixture != .alone {
        let code = try await phone.createInvite(logID: id).code
        _ = try await peer.acceptInvite(code: code, displayName: "Sage", caregiverID: peerID)
      }
      return id
    }

    func recoverLog(caregiverID: UUID) async throws -> RecoveredMembership? {
      if practice, joining, !guestLoaded, FileManager.default.fileExists(atPath: guestFile.path) {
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
      if practice {
        let guest = Guest(caregiverID: caregiverID, joinID: guestJoinID)
        try JSONEncoder().encode(guest).write(to: guestFile, options: .atomic)
      }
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
      if practice { try FileManager.default.removeItem(at: guestFile) }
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

    func endedPracticeLogs() async throws -> [EndedPracticeLog] {
      try await phone.endedPracticeLogs()
    }

    func deleteEndedPracticeLog(logID: UUID) async throws {
      try await phone.deleteEndedPracticeLog(logID: logID)
    }

    func membership(logID: UUID) async throws -> MembershipStatus {
      let status = try await phone.membership(logID: logID)
      // Revoke immediately after a successful read. Only a later check can see the removal.
      guard CaregiverQA.pollForRemoval, status == .active else { return status }
      let scope = SyncScope(accountID: localID, logID: logID, practice: practice)
      let joined = try await selectedJournal().joinReceipt(
        logID: logID, joinID: guestJoinID, scope: scope
      )?.completed
      if joined == true, !removedByPeer {
        removedByPeer = true
        try await peer.removeMember(logID: logID, userID: localID, joinID: guestJoinID)
        if practice { try FileManager.default.removeItem(at: guestFile) }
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
      guard liveMembership != nil, let fixture = CaregiverQA.sharingFixture,
        let now = DateComponents(calendar: .current, year: 2026, month: 1, day: 5, hour: 12).date
      else { return nil }
      var diagnostics = fixture.diagnostics
      if SyncPolicy.realDataEnabled {
        // Keep the real enrollment and local-only accounting; stage the transient health states.
        guard sharingPhase == .active, let liveReport = live.diagnostics(for: self),
          liveReport.lastSync != nil
        else {
          return nil
        }
        diagnostics = SyncDiagnostics(
          lastSync: now.addingTimeInterval(-86_400), pendingCount: 2,
          localOnlyCount: liveReport.localOnlyCount, lastErrorCode: diagnostics.lastErrorCode,
          status: diagnostics.status)
      }
      return SharingStatus(
        phase: .active, roster: sharingRoster, diagnostics: diagnostics, now: now)
    }
  }
#endif
