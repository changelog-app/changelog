import Foundation
import Testing

@testable import Core

/// Keeps every row and summary it gets. Membership comes from `endpoint`.
actor LiveStore: LiveSyncTransport {
  let endpoint: (any MembershipTransport)?
  private var membershipFailure: SyncFailure?
  init(endpoint: (any MembershipTransport)? = nil) { self.endpoint = endpoint }

  func failMembership(_ failure: SyncFailure?) { membershipFailure = failure }
  func membership(logID: UUID) async throws -> MembershipStatus {
    if let membershipFailure { throw membershipFailure }
    return try await endpoint?.membership(logID: logID) ?? .active
  }
  func leave(logID: UUID, joinID: UUID) async throws {
    try await #require(endpoint).leave(logID: logID, joinID: joinID)
  }
  func removeMember(logID: UUID, userID: UUID, joinID: UUID) async throws {
    try await #require(endpoint).removeMember(logID: logID, userID: userID, joinID: joinID)
  }
  func deleteLog(logID: UUID) async throws {
    try await #require(endpoint).deleteLog(logID: logID)
  }

  var rows: [SyncRow] = []
  var uploads: [UUID] = []
  var summaries: [SyncSummary] = []
  var keys: [SyncCursor?] = []
  var failSummary = false
  var offline: SyncScope?
  var onPage: (@Sendable () async throws -> Void)?

  func add(_ row: SyncRow) { rows.append(row) }
  func startOutage() { failSummary = true }
  func disconnect(_ scope: SyncScope?) { offline = scope }
  func nextPage(_ action: @escaping @Sendable () async throws -> Void) { onPage = action }

  func upload(_ lines: [String], scope: SyncScope) throws -> SyncUploadReceipt {
    guard offline != scope else { throw SyncFailure.unavailable }
    let stored = try lines.map { line in
      let id = try #require(Journal.remoteID(line))
      uploads.append(id)
      if let row = rows.first(where: { $0.cursor.id == id }) { return row.line }
      let last = rows.map(\.cursor.createdAt).max() ?? Date(timeIntervalSince1970: 0)
      let cursor = SyncCursor(createdAt: last + 1, id: id)
      rows.append(SyncRow(cursor: cursor, line: " " + line))
      return " " + line
    }
    return SyncUploadReceipt(scope: scope, storedLines: stored, serverTime: .now)
  }

  func read(scope: SyncScope, after: SyncCursor?) async throws -> SyncPage {
    guard offline != scope else { throw SyncFailure.unavailable }
    keys.append(after)
    let action = onPage
    onPage = nil
    try await action?()
    return SyncPage(
      scope: scope,
      rows: rows.filter { row in after.map { row.cursor > $0 } != false }
        .sorted { $0.cursor < $1.cursor })
  }

  var details = BirthDetailsRow()
  func birthDetails(scope: SyncScope) -> BirthDetailsRow { details }
  func putBirthDetails(
    _ waiting: WaitingBirthDetails, scope: SyncScope
  ) -> BirthDetailsRow {
    details.take(waiting)
    return details
  }

  func putSummary(_ summary: SyncSummary, scope: SyncScope) throws {
    guard offline != scope else { throw SyncFailure.unavailable }
    summaries.append(summary)
    if failSummary {
      failSummary = false
      throw SyncFailure.unavailable
    }
  }
}
