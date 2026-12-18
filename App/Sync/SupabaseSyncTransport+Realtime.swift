import Core
import Foundation
import Supabase

extension SupabaseSyncTransport {
  func listen(
    onSubscribed: @escaping @Sendable (SyncScope) async throws -> Void,
    onInsert: @escaping @Sendable (SyncScope, SyncRow) async throws -> Void
  ) async throws {
    guard let client else { throw SyncFailure.unavailable }
    try await request(scope: scope) { _ in }
    // A replacement session must not reuse a channel still tearing down.
    let channel = client.channel("practice-events-\(UUID().uuidString)")
    let changes = channel.postgresChange(
      InsertAction.self, schema: "public", table: "events",
      filter: .eq("log_id", value: scope.logID.uuidString.lowercased()))
    let statuses = channel.statusChange
    do {
      try await channel.subscribeWithError()
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          var joined = false
          for await status in statuses {
            try checkAccount()
            if status == .subscribed {
              joined = true
              try await request(scope: scope) { _ in }
              try await onSubscribed(scope)
            } else if joined && status == .unsubscribed {
              throw SyncFailure.unavailable
            }
          }
        }
        group.addTask {
          for await action in changes {
            try checkAccount()
            let record = try action.decodeRecord(as: SyncEventRecord.self, decoder: JSONDecoder())
            try await request(scope: scope) { _ in }
            try await onInsert(scope, record.row(in: scope))
          }
        }
        defer { group.cancelAll() }
        try await group.next()
      }
      try Task.checkCancellation()
      throw SyncFailure.unavailable
    } catch {
      await client.removeChannel(channel)
      if Task.isCancelled { throw CancellationError() }
      throw error as? SyncFailure ?? .unavailable
    }
  }
}
