#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation
  import notify

  /// `-qaLogReturn offer|several|lost`: a signed-in caregiver on a phone the server doesn't know.
  /// With `several`, the reply waits for the UI test's signal, then the connection drops.
  @MainActor
  enum QALogReturnFixture {
    enum State: String { case offer, several, lost }

    static let state =
      QAHooks.enabled
      ? UserDefaults.standard.string(forKey: "qaLogReturn").flatMap(State.init(rawValue:)) : nil
    private static var phone: ReturnPhone?

    static func client(journal: Journal) -> (any MembershipClient)? {
      guard let state else { return nil }
      if let phone { return phone }
      let new = ReturnPhone(state: state, journal: journal)
      phone = new
      return new
    }
  }

  @MainActor
  private final class ReturnPhone: MembershipClient {
    private let state: QALogReturnFixture.State
    private let journal: Journal
    private let hub = InMemoryMembershipHub()
    private var seeded = false
    private let localID = SyncSession.youID
    private let peerID = SyncSession.partnerID
    private var phone: any MembershipClient { hub.endpoint(userID: localID) }
    var userID: UUID? { localID }

    init(state: QALogReturnFixture.State, journal: Journal) {
      self.state = state
      self.journal = journal
      hub.severalDevices = [localID]
      guard state == .several else { return }
      let drop = AsyncStream<Void> { continuation in
        var token: Int32 = 0
        notify_register_dispatch("com.kivarsha.changelog.qa-drop-return", &token, .main) { _ in
          continuation.yield(())
          continuation.finish()
        }
        let registered = token
        continuation.onTermination = { _ in notify_cancel(registered) }
      }
      hub.beforeReturn = {
        for await _ in drop {}
        throw URLError(.notConnectedToInternet)
      }
    }

    func pinned(to userID: UUID) throws -> any MembershipClient {
      _ = try phone.pinned(to: userID)
      return self
    }

    private func seed() async throws {
      guard !seeded else { return }
      seeded = true
      let shared = try line(day: 4, by: peerID)
      try await join(ownerID: peerID, names: ["Robin"], lines: [shared], start: 3)
      switch state {
      case .offer:
        let own = try [3, 5].map { try line(day: $0, by: nil) }
        guard try await journal.merge(own).rejected == 0 else { throw JournalError.corrupted }
      case .several:
        try await join(ownerID: UUID(), names: ["Sage", "Partner"], lines: [], start: 1)
      case .lost:
        let logID = try await phone.accountLogs().logs[0].id
        let owner = hub.endpoint(userID: peerID)
        guard let member = try await owner.roster(logID: logID).first(where: { !$0.isSelf }),
          let joinID = member.joinID
        else { throw MembershipError.unavailable }
        try await owner.removeMember(logID: logID, userID: member.id, joinID: joinID)
      }
    }

    private func join(ownerID: UUID, names: [String], lines: [String], start: Int) async throws {
      let logID = UUID()
      hub.seed(
        logID: logID, ownerID: ownerID, ownerName: names[0], lines: lines,
        startedAt: try date(day: start))
      let owner = hub.endpoint(userID: ownerID)
      for (id, name) in [(localID, "Sage")] + names.dropFirst().map({ (UUID(), $0) }) {
        let code = try await owner.createInvite(logID: logID).code
        _ = try await hub.endpoint(userID: id).acceptInvite(
          code: code, displayName: name, caregiverID: UUID())
      }
    }

    private func date(day: Int) throws -> Date {
      let parts = DateComponents(calendar: .current, year: 2026, month: 1, day: day, hour: 12)
      guard let date = parts.date else { throw MembershipError.unavailable }
      return date
    }

    private func line(day: Int, by author: UUID?) throws -> String {
      let event = CareEvent(date: try date(day: day), kind: .diaper(.wet), by: author)
      guard let line = String(data: try JSONEncoder().encode(event), encoding: .utf8) else {
        throw JournalError.corrupted
      }
      return line
    }

    func accountLogs() async throws -> AccountLogs {
      try await seed()
      return try await phone.accountLogs()
    }

    func returnToLog(logID: UUID, caregiverID: UUID) async throws -> UUID {
      try await phone.returnToLog(logID: logID, caregiverID: caregiverID)
    }

    func membersOnSeveralDevices(logID: UUID) async throws -> Set<UUID> {
      try await phone.membersOnSeveralDevices(logID: logID)
    }

    func recoverLog(caregiverID: UUID) async throws -> RecoveredMembership? {
      try await phone.recoverLog(caregiverID: caregiverID)
    }

    func createLog(displayName: String, caregiverID: UUID) async throws -> UUID {
      try await phone.createLog(displayName: displayName, caregiverID: caregiverID)
    }

    func createInvite(logID: UUID) async throws -> MembershipInvite {
      try await phone.createInvite(logID: logID)
    }

    func inviteMemberName(code: String) async throws -> String? {
      try await phone.inviteMemberName(code: code)
    }

    func acceptInvite(code: String, displayName: String, caregiverID: UUID) async throws -> UUID {
      try await phone.acceptInvite(code: code, displayName: displayName, caregiverID: caregiverID)
    }

    func roster(logID: UUID) async throws -> [RosterEntry] { try await phone.roster(logID: logID) }

    func leave(logID: UUID, joinID: UUID) async throws {
      try await phone.leave(logID: logID, joinID: joinID)
    }

    func removeMember(logID: UUID, userID: UUID, joinID: UUID) async throws {
      try await phone.removeMember(logID: logID, userID: userID, joinID: joinID)
    }

    func endSharing(logID: UUID) async throws { try await phone.endSharing(logID: logID) }
    func deleteLog(logID: UUID) async throws { try await phone.deleteLog(logID: logID) }
    func leftoverLogs() async throws -> [LeftoverLog] { try await phone.leftoverLogs() }

    func deleteLeftoverLog(logID: UUID) async throws {
      try await phone.deleteLeftoverLog(logID: logID)
    }

    func membership(logID: UUID) async throws -> MembershipStatus {
      try await phone.membership(logID: logID)
    }

    func birthDetails(logID: UUID) async throws -> BirthDetailsRow {
      try await phone.birthDetails(logID: logID)
    }
    func fetchLines(logID: UUID) async throws -> [String] {
      try await phone.fetchLines(logID: logID)
    }
  }
#endif
