#if DEBUG
  import Core
  import Foundation

  @MainActor
  final class InMemoryMembershipHub {
    private struct Member {
      let recoveryNonce: UUID
      let joinID: UUID
      let displayName: String
      var status: MembershipStatus
    }

    private struct Log {
      let practice: Bool
      var members: [UUID: Member]
      let lines: [String]
    }

    private let now: () -> Date
    private let makeJoinID: () -> UUID
    private let checkStatus: () throws -> Void
    private var logs: [UUID: Log] = [:]
    private var invites: [String: (logID: UUID, expiresAt: Date)] = [:]

    init(
      now: @escaping () -> Date = { .now }, makeJoinID: @escaping () -> UUID = { UUID() },
      checkStatus: @escaping () throws -> Void = {}
    ) {
      self.now = now
      self.makeJoinID = makeJoinID
      self.checkStatus = checkStatus
    }

    func endpoint(userID: UUID?, practice: Bool = true) -> any MembershipClient {
      Endpoint(hub: self, userID: userID, practice: practice)
    }

    func seed(
      logID: UUID, practice: Bool = true, ownerID: UUID, lines: [String] = [],
      ownerCaregiverID: UUID = UUID(), ownerJoinID: UUID = UUID()
    ) {
      let owner = Member(
        recoveryNonce: ownerCaregiverID, joinID: ownerJoinID, displayName: "Owner", status: .owner)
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
        let id = try caller()
        let matches = hub.logs.compactMap { logID, log -> RecoveredMembership? in
          guard log.practice == practice, let member = log.members[id],
            member.recoveryNonce == caregiverID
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
          recoveryNonce: caregiverID, joinID: hub.makeJoinID(),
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

      func acceptInvite(code: String, displayName: String, caregiverID: UUID) throws -> UUID {
        let id = try caller()
        let name = try checkedName(displayName)
        guard MembershipInvite.validCode(code), let invite = hub.invites[code],
          hub.now() < invite.expiresAt, let log = hub.logs[invite.logID], log.practice == practice,
          log.members[id] == nil, try recoverLog(caregiverID: caregiverID) == nil
        else { throw MembershipError.invalidInvite }
        hub.logs[invite.logID]?.members[id] = Member(
          recoveryNonce: caregiverID, joinID: hub.makeJoinID(), displayName: name, status: .pending)
        hub.invites.removeValue(forKey: code)
        return invite.logID
      }

      func pendingMembers(logID: UUID) throws -> [PendingCaregiver] {
        try members(logID: logID, status: .pending)
      }

      func activeMembers(logID: UUID) throws -> [PendingCaregiver] {
        try members(logID: logID, status: .active)
      }

      private func members(logID: UUID, status: MembershipStatus) throws -> [PendingCaregiver] {
        try requireOwner(logID)
        return hub.logs[logID]!.members.compactMap { id, member in
          guard member.status == status else { return nil }
          return PendingCaregiver(id: id, displayName: member.displayName, joinID: member.joinID)
        }.sorted { $0.id.uuidString < $1.id.uuidString }
      }

      func approve(logID: UUID, userID: UUID) throws {
        try requireOwner(logID)
        guard hub.logs[logID]?.members[userID]?.status == .pending else {
          throw MembershipError.forbidden
        }
        hub.logs[logID]?.members[userID]?.status = .active
      }

      func decline(logID: UUID, userID: UUID, joinID: UUID) throws {
        try requirePending(logID, userID, joinID)
        hub.logs[logID]?.members.removeValue(forKey: userID)
      }

      private func requirePending(_ logID: UUID, _ id: UUID, _ joinID: UUID) throws {
        try requireOwner(logID)
        guard let member = hub.logs[logID]?.members[id], member.status == .pending,
          member.joinID == joinID
        else {
          throw MembershipError.forbidden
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
          member.status == .pending || member.status == .active
        else { throw MembershipError.forbidden }
        hub.logs[logID]?.members.removeValue(forKey: userID)
      }

      func deleteLog(logID: UUID) throws {
        try requireOwner(logID)
        hub.logs.removeValue(forKey: logID)
        hub.invites = hub.invites.filter { $0.value.logID != logID }
      }

      func membership(logID: UUID) throws -> MembershipStatus {
        let id = try caller()
        try hub.checkStatus()
        guard let log = hub.logs[logID], log.practice == practice else { return .none }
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
