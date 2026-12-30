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
    let seen: [UUID]
    let agreed: Int64?
  }

  let logID: UUID
  let changes: BirthDetailsChanges

  enum CodingKeys: String, CodingKey {
    case logID = "log_id"
    case changes
  }

  init(logID: UUID, waiting: WaitingBirthDetails) {
    self.logID = logID
    changes = BirthDetailsChanges(
      birthDate: waiting.birthDate.map(Self.field), sex: waiting.sex.map(Self.field))
  }

  private static func field<Value>(_ waiting: WaitingDetail<Value>) -> Field<Value> {
    let change = waiting.change
    return Field(
      id: change.id, value: change.value, wall: change.stamp.wall, counter: change.stamp.counter,
      seen: waiting.seen, agreed: waiting.agreedRevision)
  }
}

private struct StoredBirthDetailsRow: Decodable {
  let logID: UUID
  let revision: Int64
  let birthDate: BirthDate?
  let birthDateID: UUID?
  let birthDateWall: Int64?
  let birthDateCounter: Int64?
  let sex: BabySex?
  let sexID: UUID?
  let sexWall: Int64?
  let sexCounter: Int64?

  enum CodingKeys: String, CodingKey {
    case logID = "log_id"
    case revision
    case birthDate = "birth_date"
    case birthDateID = "birth_date_id"
    case birthDateWall = "birth_date_wall"
    case birthDateCounter = "birth_date_counter"
    case sex
    case sexID = "sex_id"
    case sexWall = "sex_wall"
    case sexCounter = "sex_counter"
  }

  func row(in expected: UUID) throws -> BirthDetailsRow {
    guard logID == expected else { throw SyncFailure.invalidResponse }
    return BirthDetailsRow(
      details: BirthDetails(
        birthDate: Self.detail(birthDateID, birthDate, birthDateWall, birthDateCounter),
        sex: Self.detail(sexID, sex, sexWall, sexCounter)),
      revision: revision)
  }

  private static func detail<Value>(
    _ id: UUID?, _ value: Value?, _ wall: Int64?, _ counter: Int64?
  ) -> BirthDetail<Value>? {
    guard let id, let wall, let counter else { return nil }
    return BirthDetail(id: id, value: value, stamp: .init(wall: wall, counter: counter))
  }
}
