import CryptoKit
import Foundation
import Supabase

extension PushDevices {
  static func connect(
    user: UUID, auth: AuthClient, url: URL, key: String, network: URLSession
  ) async throws -> Connection {
    guard auth.currentUser?.id == user else { throw AccountRequestError.unavailable }
    let session = try await auth.session
    guard session.user.id == user, auth.currentUser?.id == user else {
      throw AccountRequestError.unavailable
    }
    let database = PostgrestClient(
      url: url.appending(path: "rest/v1"), headers: ["apikey": key],
      logger: nil, fetch: { try await network.data(for: $0) }, retryEnabled: false
    ).setAuth(session.accessToken)
    return Connection(
      register: { binding, token in
        try await database.rpc(
          "register_push_device",
          params: [
            "p_device": binding.device.uuidString, "p_log": binding.member.log.uuidString,
            "p_token": token, "p_caregiver": binding.member.join.uuidString,
          ] as [String: String?]
        ).execute()
      },
      remove: { target in
        try await database.from("devices").delete().eq("id", value: target.device)
          .eq("user_id", value: user).execute()
      },
      registerWidgetKey: { binding in
        let member = binding.member
        let access = try WidgetCredentials.provision(
          device: binding.device, user: member.user, log: member.log, join: member.join,
          endpoint: url.appending(path: "functions/v1/widget-summary"), practice: false)
        let digest = hex(Data(SHA256.hash(data: access.key)))
        try await database.rpc(
          "register_widget_key",
          params: ["device_id": binding.device.uuidString, "key_hash": "\\x" + digest]
        ).execute()
        // Without the value the widget shows what this phone knows. The next start tries again.
        if let value = try? widgetValue(member) {
          try? WidgetCredentials.update(widgetValue: value, log: member.log)
        }
      },
      uploadWidgetToken: { binding, token in
        try await database.from("devices").update(["widget_token": token])
          .eq("id", value: binding.device).eq("user_id", value: user)
          .eq("log_id", value: binding.member.log).select("id").single().execute()
      })
  }

  /// Opens only the box a widget shows, nothing else in the log.
  private static func widgetValue(_ member: CaregiverFlow.LiveMembership) throws -> Data? {
    let file = CaregiverMembershipFile(
      directory: URL.applicationSupportDirectory, project: CaregiverIdentity.project,
      userID: member.user)
    guard let record = try file.read(), record.logID == member.log else { return nil }
    return try LogKeychain(group: PhoneCredentials.keychainGroup)
      .read(for: member.log, check: record.keyCheck).widgetValue.withUnsafeBytes { Data($0) }
  }
}
