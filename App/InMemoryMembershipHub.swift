#if DEBUG
  import Core
  import Foundation

  @MainActor
  final class InMemoryMembershipHub {
    private struct Member {
      var recoveryNonces: Set<UUID>
      let joinID: UUID
      let displayName: String
      let status: MembershipStatus
    }

    private struct Log {
      let practice: Bool
      var endedAt: Date?
      var ended: Bool { endedAt != nil }
      var members: [UUID: Member]
      let lines: [String]
    }

    private let now: () -> Date
    private let makeJoinID: () -> UUID
    private let checkStatus: () throws -> Void
    private let checkRoster: @MainActor () async throws -> Void
    var checkRecovery: () throws -> Void = {}
    var didAccept: () throws -> Void = {}
    private var logs: [UUID: Log] = [:]
    private var invites: [String: (logID: UUID, expiresAt: Date)] = [:]

    init(
      now: @escaping () -> Date = { .now }, makeJoinID: @escaping () -> UUID = { UUID() },
      checkStatus: @escaping () throws -> Void = {},
      checkRoster: @escaping @MainActor () async throws -> Void = {}
    ) {
      self.now = now
      self.makeJoinID = makeJoinID
      self.checkStatus = checkStatus
      self.checkRoster = checkRoster
    }

    func endpoint(userID: UUID?, practice: Bool = true) -> any MembershipClient {
      Endpoint(hub: self, userID: userID, practice: practice)
    }

    func seed(
      logID: UUID, practice: Bool = true, ownerID: UUID, lines: [String] = [],
      ownerCaregiverID: UUID = UUID(), ownerJoinID: UUID = UUID()
    ) {
      let owner = Member(
        recoveryNonces: [ownerCaregiverID], joinID: ownerJoinID, displayName: "Owner",
        status: .owner)
      logs[logID] = Log(practice: practice, members: [ownerID: owner], lines: lines)
    }

    func seedInvite(code: String, expiresAt: Date, logID: UUID) {
      invites[code] = (logID, expiresAt)
    }

    private struct Endpoint: MembershipClient {
      let hub: InMemoryMembershipHub
      let userID: UUID?
      let practice: Bool

      func pinned(to userID: UUID) throws -> any MembershipClient {
        guard self.userID == userID else { throw MembershipError.unavailable }
        return self
      }

      private func caller() throws -> UUID {
        guard let userID else { throw MembershipError.unavailable }
        return userID
      }

      private func requireOwner(_ logID: UUID) throws {
        guard try membership(logID: logID) == .owner else { throw MembershipError.forbidden }
      }

      func recoverLog(caregiverID: UUID) throws -> RecoveredMembership? {
        try hub.checkRecovery()
        let id = try caller()
        let matches = hub.logs.compactMap { logID, log -> RecoveredMembership? in
          guard !log.ended, log.practice == practice, let member = log.members[id],
            member.recoveryNonces.contains(caregiverID)
          else { return nil }
          return RecoveredMembership(logID: logID, joinID: member.joinID)
        }
        guard matches.count <= 1 else { throw MembershipError.unavailable }
        return matches.first
      }

      func createLog(displayName: String, caregiverID: UUID) throws -> UUID {
        guard try recoverLog(caregiverID: caregiverID) == nil else {
          throw MembershipError.unavailable
        }
        let owner = try Member(
          recoveryNonces: [caregiverID], joinID: hub.makeJoinID(),
          displayName: checkedName(displayName),
          status: .owner)
        let id = UUID()
        hub.logs[id] = try Log(practice: practice, members: [caller(): owner], lines: [])
        return id
      }

      func createInvite(logID: UUID) throws -> MembershipInvite {
        try requireOwner(logID)
        let code = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let expiry = hub.now().addingTimeInterval(600)
        hub.invites[code] = (logID, expiry)
        return MembershipInvite(code: code, expiresAt: expiry)
      }

      private func invitedLog(code: String) -> UUID? {
        guard MembershipInvite.validCode(code), let invite = hub.invites[code],
          hub.now() < invite.expiresAt, let log = hub.logs[invite.logID],
          !log.ended, log.practice == practice
        else { return nil }
        return invite.logID
      }

      func inviteMemberName(code: String) throws -> String? {
        let id = try caller()
        guard let logID = invitedLog(code: code) else { return nil }
        return hub.logs[logID]?.members[id]?.displayName
      }

      func acceptInvite(code: String, displayName: String, caregiverID: UUID) throws -> UUID {
        let id = try caller()
        guard let logID = invitedLog(code: code) else { throw MembershipError.invalidInvite }
        let existing = hub.logs[logID]?.members[id]
        let name = try existing?.displayName ?? checkedName(displayName)
        if let bound = try recoverLog(caregiverID: caregiverID), bound.logID != logID {
          throw MembershipError.invalidInvite
        }
        var member =
          existing
          ?? Member(
            recoveryNonces: [], joinID: hub.makeJoinID(), displayName: name, status: .active)
        member.recoveryNonces.insert(caregiverID)
        hub.logs[logID]?.members[id] = member
        hub.invites.removeValue(forKey: code)
        try hub.didAccept()
        return logID
      }

      func roster(logID: UUID) async throws -> [RosterEntry] {
        let callerID = try caller()
        let initial = try membership(logID: logID)
        guard initial == .owner || initial == .active, let log = hub.logs[logID] else {
          throw MembershipError.forbidden
        }
        try await hub.checkRoster()
        guard try membership(logID: logID) == initial else { throw MembershipError.forbidden }
        return log.members.compactMap { id, member -> RosterEntry? in
          guard member.status == .owner || member.status == .active else { return nil }
          return RosterEntry(
            id: id, displayName: member.displayName,
            role: member.status == .owner ? .owner : .partner, isSelf: id == callerID,
            joinID: initial == .owner || id == callerID ? member.joinID : nil)
        }.sorted {
          if $0.role != $1.role { return $0.role == .owner }
          if $0.displayName != $1.displayName { return $0.displayName < $1.displayName }
          return $0.id.uuidString < $1.id.uuidString
        }
      }

      func leave(logID: UUID, joinID: UUID) throws {
        let current = try membership(logID: logID)
        let id = try caller()
        guard current == .active,
          hub.logs[logID]?.members[id]?.joinID == joinID
        else { throw MembershipError.forbidden }
        hub.logs[logID]?.members.removeValue(forKey: id)
      }

      func removeMember(logID: UUID, userID: UUID, joinID: UUID) throws {
        try requireOwner(logID)
        guard let member = hub.logs[logID]?.members[userID], member.joinID == joinID,
          member.status == .active
        else { throw MembershipError.forbidden }
        hub.logs[logID]?.members.removeValue(forKey: userID)
      }

      func endSharing(logID: UUID) throws {
        let id = try caller()
        guard let log = hub.logs[logID], log.practice == practice, log.members[id]?.status == .owner
        else { throw MembershipError.forbidden }
        if !log.ended { hub.logs[logID]?.endedAt = hub.now() }
        hub.invites = hub.invites.filter { $0.value.logID != logID }
      }

      func endedPracticeLogs() throws -> [EndedPracticeLog] {
        let id = try caller()
        guard practice == !SyncPolicy.realDataEnabled else { throw MembershipError.forbidden }
        return hub.logs.compactMap { logID, log -> EndedPracticeLog? in
          guard log.practice == practice, log.members[id]?.status == .owner,
            let endedAt = log.endedAt
          else { return nil }
          return EndedPracticeLog(id: logID, endedAt: endedAt)
        }.sorted { $0.endedAt > $1.endedAt }
      }

      func deleteEndedPracticeLog(logID: UUID) throws {
        guard practice == !SyncPolicy.realDataEnabled, hub.logs[logID]?.ended == true else {
          throw MembershipError.forbidden
        }
        try deleteLog(logID: logID)
      }

      func deleteLog(logID: UUID) throws {
        try endSharing(logID: logID)
        hub.logs.removeValue(forKey: logID)
      }

      func membership(logID: UUID) throws -> MembershipStatus {
        let id = try caller()
        try hub.checkStatus()
        guard let log = hub.logs[logID], !log.ended, log.practice == practice else { return .none }
        return log.members[id]?.status ?? .none
      }

      func fetchLines(logID: UUID) throws -> [String] {
        let status = try membership(logID: logID)
        guard status == .owner || status == .active else { throw MembershipError.forbidden }
        return hub.logs[logID]!.lines
      }
    }
  }
#endif
