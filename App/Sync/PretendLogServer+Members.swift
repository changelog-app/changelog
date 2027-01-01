#if DEBUG
  import Foundation
  import Supabase

  /// Invites, a second phone and who is in a log, as `encrypted_logs.sql` leaves them.
  extension PretendLogServer.State {
    mutating func callMembers(
      _ function: String, _ values: Values, _ caller: UUID
    ) throws -> AnyJSON? {
      switch function {
      case "create_invite":
        guard let log = values.id("log_id").flatMap({ logs[$0] }), log.owner == caller else {
          throw Refusal.notActive
        }
        let code = UUID().uuidString.lowercased().replacing("-", with: "")
        let expires = now + inviteSeconds * 1_000_000
        invites = invites.filter { $0.value.log != log.id || $0.value.consumedBy != nil }
        invites[code] = .init(log: log.id, expires: expires)
        return ["code": .string(code), "expires_at": .string(Self.timestamp(expires))]
      case "return_to_log":
        guard let nonce = values.id("device_nonce") else { throw Refusal.missing }
        guard let log = values.id("log_id").flatMap({ logs[$0] }),
          let own = log.members.first(where: { $0.user == caller })
        else { throw Refusal.invite }
        try bind(.init(log: log.id, user: caller, nonce: nonce))
        return .string(own.caregiver.uuidString.lowercased())
      case "members_on_several_devices":
        let log = try log(ofMember: caller, values)
        let several = log.members.filter { onSeveralDevices.contains($0.user) }
        return .array(several.map { .string($0.user.uuidString.lowercased()) })
      default: return nil
      }
    }

    mutating func deleteMember(_ query: [String: [String]], _ caller: UUID) -> AnyJSON {
      func id(_ name: String) -> UUID? {
        query[name]?.first?.dropping("eq.").flatMap(UUID.init(uuidString:))
      }
      guard let logID = id("log_id"), let log = logs[logID], let user = id("user_id"),
        user != log.owner, caller == user || caller == log.owner,
        let member = log.members.first(where: { $0.user == user }),
        member.caregiver == id("caregiver_id")
      else { return [] }
      logs[logID]?.members.removeAll { $0.user == user }
      phones = phones.filter { $0.log != logID || $0.user != user }
      widgetKeys = widgetKeys.filter { $0.value.log != logID || $0.value.user != user }
      return [
        [
          "user_id": .string(user.uuidString.lowercased()),
          "caregiver_id": .string(member.caregiver.uuidString.lowercased()),
        ]
      ]
    }
  }
#endif
