import Core
import Foundation
import Supabase

extension PostgrestClient {
  /// Call only for a verified member.
  func birthDetails(in logID: UUID) async throws -> BirthDetailsRow {
    let rows: [StoredBirthDetailsRow] = try await from("birth_details").select()
      .eq("log_id", value: logID).execute().value
    guard rows.count <= 1 else { throw SyncFailure.invalidResponse }
    return try rows.first?.row(in: logID) ?? BirthDetailsRow()
  }

  func putBirthDetails(
    _ waiting: WaitingBirthDetails, in logID: UUID
  ) async throws -> BirthDetailsRow {
    let request = BirthDetailsRequest(logID: logID, waiting: waiting)
    let stored: StoredBirthDetailsRow =
      try await rpc("put_birth_details", params: request).execute().value
    return try stored.row(in: logID)
  }
}

extension SupabaseSyncTransport {
  func birthDetails(scope: SyncScope) async throws -> BirthDetailsRow {
    try await request(scope: scope) { try await $0.birthDetails(in: scope.logID) }
  }

  func putBirthDetails(
    _ waiting: WaitingBirthDetails, scope: SyncScope
  ) async throws -> BirthDetailsRow {
    try await request(scope: scope) { try await $0.putBirthDetails(waiting, in: scope.logID) }
  }
}

private struct BirthDetailsChanges: Encodable {
  let birthDate: BirthDetailsRequest.Field<BirthDate>?
  let sex: BirthDetailsRequest.Field<BabySex>?

  enum CodingKeys: String, CodingKey {
    case birthDate = "birth_date"
    case sex
  }
}

private struct BirthDetailsRequest: Encodable {
  struct Field<Value: Encodable>: Encodable {
    let id: UUID
    let value: Value?
    let wall: Int64
    let counter: Int64
    let seen: UUID?
  }

  let logID: UUID
  let changes: BirthDetailsChanges
  let agreedRevision: Int64?

  enum CodingKeys: String, CodingKey {
    case logID = "log_id"
    case changes
    case agreedRevision = "agreed_revision"
  }

  init(logID: UUID, waiting: WaitingBirthDetails) {
    self.logID = logID
    changes = BirthDetailsChanges(
      birthDate: Self.field(waiting.changes.birthDate), sex: Self.field(waiting.changes.sex))
    agreedRevision = waiting.agreedRevision
  }

  private static func field<Value>(_ detail: BirthDetail<Value>?) -> Field<Value>? {
    detail.map {
      Field(
        id: $0.id, value: $0.value, wall: $0.stamp.wall, counter: $0.stamp.counter, seen: $0.seen)
    }
  }
}

private struct StoredBirthDetailsRow: Decodable {
  let logID: UUID
  let revision: Int64
  let birthDate: BirthDate?
  let birthDateID: UUID?
  let birthDateWall: Int64?
  let birthDateCounter: Int64?
  let birthDateSeen: UUID?
  let sex: BabySex?
  let sexID: UUID?
  let sexWall: Int64?
  let sexCounter: Int64?
  let sexSeen: UUID?

  enum CodingKeys: String, CodingKey {
    case logID = "log_id"
    case revision
    case birthDate = "birth_date"
    case birthDateID = "birth_date_id"
    case birthDateWall = "birth_date_wall"
    case birthDateCounter = "birth_date_counter"
    case birthDateSeen = "birth_date_seen"
    case sex
    case sexID = "sex_id"
    case sexWall = "sex_wall"
    case sexCounter = "sex_counter"
    case sexSeen = "sex_seen"
  }

  func row(in expected: UUID) throws -> BirthDetailsRow {
    guard logID == expected else { throw SyncFailure.invalidResponse }
    return BirthDetailsRow(
      details: BirthDetails(
        birthDate: Self.detail(
          birthDateID, birthDate, birthDateWall, birthDateCounter, birthDateSeen),
        sex: Self.detail(sexID, sex, sexWall, sexCounter, sexSeen)),
      revision: revision)
  }

  private static func detail<Value>(
    _ id: UUID?, _ value: Value?, _ wall: Int64?, _ counter: Int64?, _ seen: UUID?
  ) -> BirthDetail<Value>? {
    guard let id, let wall, let counter else { return nil }
    return BirthDetail(
      id: id, value: value, stamp: .init(wall: wall, counter: counter), seen: seen)
  }
}
