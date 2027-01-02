import Core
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
    return connection(
      user: user, token: session.accessToken, url: url, key: key,
      fetch: { try await network.data(for: $0) })
  }

  typealias ProvisionWidget = @MainActor (Binding, URL) throws -> WidgetCredentials.Access

  /// All this iPhone tells the server about its pushes and its widget.
  static func connection(
    user: UUID, token: String, url: URL, key: String,
    provision: @escaping ProvisionWidget = { binding, endpoint in
      let member = binding.member
      return try WidgetCredentials.provision(
        device: binding.device, user: member.user, log: member.log, join: member.join,
        endpoint: endpoint, practice: false)
    },
    fetch: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
  ) -> Connection {
    let database = PostgrestClient(
      url: url.appending(path: "rest/v1"), headers: ["apikey": key],
      logger: nil, fetch: fetch, retryEnabled: false
    ).setAuth(token)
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
        let access = try provision(
          binding, url.appending(path: "functions/v1/widget-summary"))
        let digest = hex(Data(SHA256.hash(data: access.key)))
        try await database.rpc(
          "register_widget_key",
          params: ["device_id": binding.device.uuidString, "key_hash": "\\x" + digest]
        ).execute()
        // Without the value the widget shows what this phone knows. The next start tries again.
        Report.attempt(.saveWidgetKey) {
          guard let value = try widgetValue(member) else { return }
          try WidgetCredentials.update(widgetValue: value, log: member.log)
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
    return try LogKeychain().read(for: member.log, check: record.keyCheck)
      .widgetValue.withUnsafeBytes { Data($0) }
  }
}
