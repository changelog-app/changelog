import Core
import Foundation
import Supabase

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

extension SupabaseSyncTransport {
  private func endpoint(_ database: PostgrestClient) -> PostgrestMembership {
    PostgrestMembership(database: database, caller: scope.accountID, practice: scope.practice)
  }

  func membership(logID: UUID) async throws -> MembershipStatus {
    guard logID == scope.logID else { throw SyncFailure.unauthorized }
    return try await authenticated(scope: scope) { try await endpoint($0).membership(logID: logID) }
  }

  func leave(logID: UUID, joinID: UUID) async throws {
    guard logID == scope.logID, joinID == caregiverID else { throw SyncFailure.unauthorized }
    try await request(scope: scope) { try await endpoint($0).leave(logID: logID, joinID: joinID) }
  }

  func removeMember(logID: UUID, userID: UUID, joinID: UUID) async throws {
    guard logID == scope.logID else { throw SyncFailure.unauthorized }
    try await request(scope: scope) {
      try await endpoint($0).removeMember(logID: logID, userID: userID, joinID: joinID)
    }
  }

  func endSharing(logID: UUID) async throws {
    guard logID == scope.logID else { throw SyncFailure.unauthorized }
    try await authenticated(scope: scope) { try await endpoint($0).endSharing(logID: logID) }
  }

  func deleteLog(logID: UUID) async throws {
    guard logID == scope.logID else { throw SyncFailure.unauthorized }
    try await authenticated(scope: scope) { try await endpoint($0).deleteLog(logID: logID) }
  }
}

private struct SyncEnrollment: Decodable {
  let caregiverID: UUID
  enum CodingKeys: String, CodingKey { case caregiverID = "caregiver_id" }
}

struct SupabaseSyncTransport: LiveSyncTransport {
  let scope: SyncScope
  private let caregiverID: UUID
  let client: SupabaseClient?
  private let database: @Sendable () async throws -> PostgrestClient
  let checkAccount: @Sendable () throws -> Void

  private static let network: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    return URLSession(configuration: config)
  }()

  private static func headers(_ device: UUID?) -> [String: String] {
    device.map { ["x-device-id": $0.uuidString] } ?? [:]
  }

  init(
    client: SupabaseClient, scope: SyncScope, caregiverID: UUID,
    device: @escaping @Sendable () -> UUID?
  ) {
    self.scope = scope
    self.caregiverID = caregiverID
    self.client = client
    let check: @Sendable () throws -> Void = {
      try Self.checkOpen { PhoneErase.blocked }
      guard let user = client.auth.currentUser else { throw SyncFailure.authentication }
      guard user.id == scope.accountID else { throw SyncFailure.unauthorized }
      guard
        user.identities?.contains(where: { $0.userId == user.id && $0.provider == "apple" }) == true
      else { throw SyncFailure.authentication }
    }
    checkAccount = check
    database = {
      try check()
      let session = try await client.auth.session
      guard session.user.id == scope.accountID else { throw SyncFailure.unauthorized }
      guard case .configured(let url, let key) = SyncConfig.current else {
        throw SyncFailure.unavailable
      }
      return PostgrestClient(
        url: url.appending(path: "rest/v1"),
        headers: Self.headers(device()).merging(["apikey": key]) { $1 }, logger: nil,
        fetch: { request in
          try check()
          let result = try await Self.fetch(request, using: Self.network)
          try check()
          return result
        }
      ).setAuth(session.accessToken)
    }
  }

  #if DEBUG
    init(
      scope: SyncScope, caregiverID: UUID, url: URL, network: URLSession,
      device: @escaping @Sendable () -> UUID? = { nil },
      erasing: @escaping @Sendable () -> Bool = { false }
    ) {
      self.scope = scope
      self.caregiverID = caregiverID
      client = nil
      let check: @Sendable () throws -> Void = { try Self.checkOpen(erasing) }
      database = {
        PostgrestClient(
          url: url, headers: Self.headers(device()),
          fetch: {
            try check()
            return try await Self.fetch($0, using: network)
          }, retryEnabled: false)
      }
      checkAccount = check
    }
  #endif

  /// Before every request: an erase can start once a pass is past its membership check.
  private static func checkOpen(_ erasing: () -> Bool) throws {
    try Task.checkCancellation()
    guard !erasing() else { throw CancellationError() }
  }

  private static func fetch(_ request: URLRequest, using network: URLSession) async throws -> (
    Data, URLResponse
  ) {
    let result = try await network.data(for: request)
    if let http = result.1 as? HTTPURLResponse {
      if (500...599).contains(http.statusCode) { throw SyncFailure.unavailable }
      if [401, 403].contains(http.statusCode) { throw SyncFailure.authentication }
    }
    return result
  }

  func request<T>(
    scope requested: SyncScope, _ body: (PostgrestClient) async throws -> T
  ) async throws -> T {
    try await authenticated(scope: requested) { pinned in
      try await verifyEnrollment(using: pinned)
      try checkAccount()
      return try await body(pinned)
    }
  }

  private func authenticated<T>(
    scope requested: SyncScope, _ body: (PostgrestClient) async throws -> T
  ) async throws -> T {
    guard requested == scope, scope.practice == !SyncPolicy.realDataEnabled else {
      throw SyncFailure.unauthorized
    }
    do {
      try checkAccount()
      let pinned = try await database()
      try checkAccount()
      let result = try await body(pinned)
      try checkAccount()
      return result
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as SyncFailure {
      throw error
    } catch let error as URLError {
      throw SyncFailure.classify(error)
    } catch let error as PostgrestError where error.code == "42501" {
      throw SyncFailure.authentication
    } catch AuthError.api(_, _, _, let response) where response.statusCode >= 500 {
      throw SyncFailure.unavailable
    } catch is AuthError {
      throw SyncFailure.authentication
    } catch let error as HTTPError where error.response.statusCode >= 500 {
      throw SyncFailure.unavailable
    } catch {
      throw SyncFailure.invalidResponse
    }
  }

  private func verifyEnrollment(using pinned: PostgrestClient) async throws {
    // Rejoining the same log creates a new caregiver ID. Old work must not cross enrollments.
    let rows: [SyncEnrollment] = try await pinned.from("members").select(
      "caregiver_id,logs!inner(practice)"
    )
    .eq("user_id", value: scope.accountID).eq("log_id", value: scope.logID)
    .eq("caregiver_id", value: caregiverID).eq("status", value: "active")
    .eq("logs.practice", value: scope.practice).execute().value
    guard !rows.isEmpty else { throw SyncFailure.unauthorized }
    guard rows.count == 1, rows.first?.caregiverID == caregiverID else {
      throw SyncFailure.invalidResponse
    }
  }

  func upload(_ lines: [String], scope: SyncScope) async throws -> SyncUploadReceipt {
    try await request(scope: scope) { try await write(lines, summary: nil, using: $0) }
  }

  func upload(
    _ lines: [String], scope: SyncScope, summary: SyncSummary
  ) async throws -> SyncUploadReceipt {
    try await request(scope: scope) { try await write(lines, summary: summary, using: $0) }
  }

  private func write(
    _ lines: [String], summary: SyncSummary?, using pinned: PostgrestClient
  ) async throws -> SyncUploadReceipt {
    let ids = try lines.map(SyncEventRecord.lineID)
    guard !ids.isEmpty, Set(ids).count == ids.count else { throw SyncFailure.invalidResponse }
    let inserted = try await insert(lines, summary: summary, using: pinned)
    var stored = [SyncEventRecord]()
    var time: Date?
    // The request stays whole. Only the IDs to read back are split, to bound the URL.
    for start in stride(from: 0, to: ids.count, by: 100) {
      let read: PostgrestResponse<[SyncEventRecord]> = try await pinned.from("events")
        .select("id,line,log_id,created_at").eq("log_id", value: scope.logID)
        .in("id", values: Array(ids[start..<min(start + 100, ids.count)])).execute()
      stored += read.value
      time = Self.serverDate(read.response)
    }
    let found = Set(stored.map(\.id))
    // After a refusal only the rows that were already there come back.
    guard !found.isEmpty, found.count == stored.count, found.isSubset(of: ids),
      !inserted || found.count == ids.count
    else { throw SyncFailure.invalidResponse }
    return SyncUploadReceipt(
      scope: scope, storedLines: try stored.map { try $0.row(in: scope.logID).line },
      serverTime: time)
  }

  private func insert(
    _ lines: [String], summary: SyncSummary?, using pinned: PostgrestClient
  ) async throws -> Bool {
    do {
      if let summary {
        // One transaction. An app that iOS ends in between can't leave widgets without the entries.
        var params = try parameters(summary)
        params["lines"] = .array(lines.map { .string($0) })
        params["seen"] = summary.through.map { .string($0.uuidString) } ?? .null
        try await pinned.rpc("add_events", params: params).execute()
      } else {
        try await pinned.from("events").upsert(
          lines.map { ["log_id": scope.logID.uuidString, "line": $0] },
          onConflict: "log_id,id", returning: .minimal, ignoreDuplicates: true
        ).execute()
      }
      return true
    } catch let error as PostgrestError where error.code == "23505" {
      return false
    } catch let error as PostgrestError where error.code == "23514" {
      throw SyncFailure.refused
    }
  }

  private static func serverDate(_ response: HTTPURLResponse) -> Date? {
    guard let text = response.value(forHTTPHeaderField: "Date") else { return nil }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(secondsFromGMT: 0)
    format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return format.date(from: text)
  }

  func read(scope: SyncScope, after: SyncCursor?) async throws -> SyncPage {
    try await request(scope: scope) { pinned in
      try await SyncPage(scope: scope, rows: pinned.events(in: scope.logID, after: after))
    }
  }

  func putSummary(_ summary: SyncSummary, scope: SyncScope) async throws {
    try await request(scope: scope) { pinned in
      try await pinned.rpc("put_summary", params: parameters(summary)).execute()
    }
  }

  private func parameters(_ summary: SyncSummary) throws -> [String: AnyJSON] {
    var fields: [String: AnyJSON] = [
      "last_feed_at_ms": summary.lastFeedAtMs.map { .integer(Int($0)) } ?? .null,
      "last_diaper_at_ms": summary.lastDiaperAtMs.map { .integer(Int($0)) } ?? .null,
      "nursing_since_ms": summary.nursingSinceMs.map { .integer(Int($0)) } ?? .null,
      "nursing_by": summary.nursingBy.map { .string($0.uuidString) } ?? .null,
    ]
    if let content = summary.content {
      fields["content"] = try AnyJSON(content)
      fields["through"] = summary.through.map { .string($0.uuidString) } ?? .null
    }
    return [
      "log_id": .string(scope.logID.uuidString), "fields": .object(fields),
      "hlc_w": .integer(Int(summary.stamp.wall)), "hlc_c": .integer(Int(summary.stamp.counter)),
    ]
  }
}
