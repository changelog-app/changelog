import Core
import Foundation
import Supabase

/// Every request about encrypted logs, for one account (ADR 0028). No request repeats itself:
/// the caller knows whether that is safe.
struct EncryptedLogRequests: Sendable {
  let accountID: UUID
  private let database: @Sendable () async throws -> PostgrestClient
  private let checkAccount: @Sendable () throws -> Void

  private static let network: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    return URLSession(configuration: config)
  }()

  /// - Parameter device: The phone the server leaves out when it sends pushes about an upload.
  init(
    client: SupabaseClient, accountID: UUID, device: @escaping @Sendable () -> UUID?
  ) {
    let check: @Sendable () throws -> Void = {
      try Self.checkOpen { PhoneErase.blocked }
      guard let user = client.auth.currentUser else { throw LogRequestFailure.signedOut }
      guard user.id == accountID else { throw LogRequestFailure.otherAccount }
      guard
        user.identities?.contains(where: { $0.userId == user.id && $0.provider == "apple" }) == true
      else { throw LogRequestFailure.signedOut }
    }
    self.accountID = accountID
    checkAccount = check
    database = {
      let session = try await client.auth.session
      guard session.user.id == accountID else { throw LogRequestFailure.otherAccount }
      guard case .configured(let url, let key) = SyncConfig.current else {
        throw LogRequestFailure.unavailable
      }
      return Self.database(
        url: url.appending(path: "rest/v1"), headers: Self.headers(key: key, device: device()),
        token: session.accessToken, check: check
      ) { try await ReportNetwork.data(for: $0, on: Self.network) }
    }
  }

  #if DEBUG
    /// For tests and QA: the same requests to a server that takes the account's ID as its token.
    init(
      accountID: UUID, device: UUID? = nil, url: URL,
      check: @escaping @Sendable () throws -> Void = {},
      erasing: @escaping @Sendable () -> Bool = { false },
      fetch: @escaping PostgrestClient.FetchHandler
    ) {
      let check: @Sendable () throws -> Void = {
        try Self.checkOpen(erasing)
        try check()
      }
      self.accountID = accountID
      checkAccount = check
      database = {
        Self.database(
          url: url.appending(path: "rest/v1"),
          headers: Self.headers(key: "sb_publishable_synthetic", device: device),
          token: accountID.uuidString.lowercased(), check: check, fetch: fetch)
      }
    }
  #endif

  private static func checkOpen(_ erasing: () -> Bool) throws {
    try Task.checkCancellation()
    guard !erasing() else { throw CancellationError() }
  }

  private static func headers(key: String, device: UUID?) -> [String: String] {
    ["apikey": key, "x-device-id": device?.uuidString].compactMapValues(\.self)
  }

  private static func database(
    url: URL, headers: [String: String], token: String,
    check: @escaping @Sendable () throws -> Void,
    fetch: @escaping PostgrestClient.FetchHandler
  ) -> PostgrestClient {
    PostgrestClient(
      url: url, headers: headers, logger: nil,
      fetch: { request in
        try check()
        let (data, response) = try await asked(request, fetch)
        try check()
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
          throw LogRequestFailure.invalidAnswer
        }
        guard (200...299).contains(status) else {
          let refusal = LogRequestFailure(status: status, answer: data)
          Report.problem(.askServer, refusal, request: .init(request.url), status: status)
          throw refusal
        }
        Report.say(.answered(.init(request.url)))
        return (data, response)
      }, retryEnabled: false
    ).setAuth(token)
  }

  private static func asked(
    _ request: URLRequest, _ fetch: PostgrestClient.FetchHandler
  ) async throws -> (Data, URLResponse) {
    try await Report.timed(.askServer) {
      do {
        let (data, response) = try await fetch(request)
        Report.size(.bytesSent, request.httpBody?.count ?? 0)
        Report.size(.bytesReceived, data.count)
        return (data, response)
      } catch {
        Report.problem(.askServer, error, request: .init(request.url))
        throw error
      }
    }
  }

  func send<Answer: Decodable>(
    _ request: (PostgrestClient) throws -> PostgrestBuilder
  ) async throws -> Answer {
    do {
      try checkAccount()
      let database = try await database()
      try checkAccount()
      let response: PostgrestResponse<Void> = try await request(database).execute()
      try checkAccount()
      return try JSONDecoder().decode(Answer.self, from: response.data)
    } catch let error {
      throw Self.failure(error)
    }
  }

  func call<Answer: Decodable>(
    _ function: String, _ values: [String: AnyJSON]
  ) async throws -> Answer {
    try await send { try $0.rpc(function, params: values) }
  }

  private static func failure(_ error: any Error) -> any Error {
    switch error {
    case is CancellationError, is LogRequestFailure: return error
    case let error as URLError where error.code == .cancelled: return CancellationError()
    case let error as URLError:
      let offline: [URLError.Code] = [
        .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
      ]
      return offline.contains(error.code)
        ? LogRequestFailure.offline : LogRequestFailure.unavailable
    case AuthError.api(_, _, _, let response) where response.statusCode >= 500:
      return LogRequestFailure.unavailable
    case is AuthError:
      Report.problem(.askServer, error)
      return LogRequestFailure.signedOut
    default:
      Report.problem(.askServer, error)
      return LogRequestFailure.invalidAnswer
    }
  }
}

// MARK: Starting, joining, looking

extension EncryptedLogRequests {
  /// - Parameter nonce: Finds this membership again after a lost answer.
  func start(_ key: LogKey, name: String, nonce: UUID) async throws -> EncryptedLog {
    let box = try LogName.seal(name, of: accountID, with: CheckedLogKey(starting: key))
    let log: EncryptedLog = try await call(
      "start_log",
      [
        "log_id": key.logID.json, "key_check": key.check.json, "name_box": box.json,
        "device_nonce": nonce.json,
      ])
    _ = try log.checked(key)
    return log
  }

  /// Doesn't use the invite up.
  func look(at invite: LogKeyCode.Invite) async throws -> LogInvite {
    try await call("look_at_invite", ["code": .string(invite.serverCode)])
  }

  func join(
    _ key: CheckedLogKey, invite: LogKeyCode.Invite, name: String, nonce: UUID
  ) async throws -> EncryptedLog {
    let box = try LogName.seal(name, of: accountID, with: key)
    let log: EncryptedLog = try await call(
      "join_log",
      ["code": .string(invite.serverCode), "name_box": box.json, "device_nonce": nonce.json])
    _ = try log.checked(key.key)
    return log
  }

  func myLogs() async throws -> [EncryptedLog] { try await call("my_logs", [:]) }

  func myLog(nonce: UUID) async throws -> EncryptedLog? {
    try await call("my_log_by_nonce", ["device_nonce": nonce.json])
  }

  func status(of logID: UUID) async throws -> LogStatus {
    struct Answer: Decodable { let status: LogStatus }
    let answer: AboutLog<Answer> = try await call("log_status", ["log_id": logID.json])
    return try answer.content(for: logID).status
  }

  func people(in logID: UUID) async throws -> [LogPerson] {
    struct Answer: Decodable { let people: [LogPerson] }
    let answer: AboutLog<Answer> = try await call("log_people", ["log_id": logID.json])
    return try answer.content(for: logID).people
  }

  /// Only the owner's own log. No error if there was none: `status` tells whether it's gone.
  func deleteLog(_ logID: UUID) async throws {
    struct Deleted: Decodable, Equatable { let id: UUID }
    let deleted: [Deleted] = try await send {
      try $0.from("logs").delete().eq("id", value: logID).eq("owner_id", value: accountID)
        .eq("practice", value: false).select("id")
    }
    guard deleted.allSatisfy({ $0.id == logID }) else { throw LogRequestFailure.otherLog }
  }
}

// MARK: Uploads and widget boxes

extension EncryptedLogRequests {
  /// - Parameters:
  ///   - seen: The newest upload this phone has read. Nil: none.
  ///   - widget: What widgets show once this upload is there. Too much for its box counts as not
  ///     taken and never holds up the upload.
  func add(
    _ upload: SealedUpload, seen: UUID?, widget: WidgetContent?, with key: CheckedLogKey
  ) async throws -> LogUploadAnswer {
    guard upload.logID == key.logID else { throw LogRequestFailure.otherLog }
    let box = try widget.flatMap {
      do {
        return try Self.seal($0, through: upload.id, with: key)
      } catch LogRequestFailure.tooLong {
        return nil
      }
    }
    let answer: AboutLog<AddedUpload> = try await call(
      "add_upload",
      [
        "log_id": key.logID.json, "id": upload.id.json, "box": upload.box.json,
        "seen": seen?.json ?? .null, "widget_box": box?.json ?? .null,
      ])
    let content = try answer.content(for: key.logID)
    guard content.id == upload.id else { throw LogRequestFailure.invalidAnswer }
    return content.stored
  }

  func putWidgetBox(
    _ content: WidgetContent, through upload: UUID, with key: CheckedLogKey
  ) async throws -> LogWidgetBoxAnswer {
    let box = try Self.seal(content, through: upload, with: key)
    let answer: AboutLog<PutWidgetBox> = try await call(
      "put_widget_box",
      ["log_id": key.logID.json, "through": upload.json, "box": box.json])
    return try answer.content(for: key.logID).widgetBox
  }

  private static func seal(
    _ content: WidgetContent, through upload: UUID, with key: CheckedLogKey
  ) throws -> Data {
    let bytes = try JSONEncoder().encode(content)
    do {
      return try LogBox.seal(bytes, as: .widget(through: upload), with: key.key)
    } catch LogBox.Failure.tooLong {
      throw LogRequestFailure.tooLong
    }
  }
}

/// Reads the log's ID first and the rest only if it's the one asked for.
private struct AboutLog<Content: Decodable>: Decodable {
  let logID: UUID
  private let decoded: Result<Content, any Error>

  enum CodingKeys: String, CodingKey { case logID = "log_id" }

  init(from decoder: Decoder) throws {
    logID = try decoder.container(keyedBy: CodingKeys.self).decode(UUID.self, forKey: .logID)
    decoded = Result { try Content(from: decoder) }
  }

  func content(for asked: UUID) throws -> Content {
    guard logID == asked else { throw LogRequestFailure.otherLog }
    guard case .success(let content) = decoded else { throw LogRequestFailure.invalidAnswer }
    return content
  }
}

private struct AddedUpload: Decodable {
  let id: UUID
  let stored: LogUploadAnswer

  enum CodingKeys: CodingKey { case id }

  init(from decoder: Decoder) throws {
    id = try decoder.container(keyedBy: CodingKeys.self).decode(UUID.self, forKey: .id)
    stored = try LogUploadAnswer(from: decoder)
  }
}

private struct PutWidgetBox: Decodable {
  let widgetBox: LogWidgetBoxAnswer

  enum CodingKeys: String, CodingKey { case widgetBox = "widget_box" }
}

extension UUID {
  var json: AnyJSON { .string(uuidString.lowercased()) }
}

extension Data {
  var json: AnyJSON { .string(LogBytes.text(self)) }
}
