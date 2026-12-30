import Core
import Foundation
import Supabase

extension SupabaseSyncTransport {
  static func observe(
    _ statuses: AsyncStream<RealtimeChannelStatus>, subscribed: @Sendable () async throws -> Void
  ) async throws {
    var joined = false
    for await status in statuses {
      if status == .subscribed {
        joined = true
        try await subscribed()
      } else if joined && status == .unsubscribed {
        throw SyncFailure.unavailable
      }
    }
  }

  func listen(
    onSubscribed: @escaping @Sendable (SyncScope) async throws -> Void,
    onInsert: @escaping @Sendable (SyncScope) async throws -> Void
  ) async throws {
    guard let client else { throw SyncFailure.unavailable }
    try await request(scope: scope) { _ in }
    // A replacement session must not reuse a channel still tearing down.
    let channel = client.channel("practice-events-\(UUID().uuidString)")
    let changes = channel.postgresChange(
      InsertAction.self, schema: "public", table: "events",
      filter: .eq("log_id", value: scope.logID.uuidString.lowercased()))
    let details = channel.postgresChange(
      AnyAction.self, schema: "public", table: "birth_details",
      filter: .eq("log_id", value: scope.logID.uuidString.lowercased()))
    let statuses = channel.statusChange
    let system = channel.system()
    do {
      try await channel.subscribeWithError()
      let socket = client.realtimeV2.statusChange
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { try await Self.observeSystem(system) }
        group.addTask {
          try await Self.observe(statuses) {
            try checkAccount()
            try await request(scope: scope) { _ in }
            try await onSubscribed(scope)
          }
        }
        group.addTask {
          // A socket outage may not reset the channel until the next successful reconnect.
          for await status in socket where status != .connected {
            throw SyncFailure.unavailable
          }
        }
        group.addTask {
          // Only a doorbell: rows come one at a time, and a catch-up reads them together.
          for await _ in changes {
            try checkAccount()
            try await onInsert(scope)
          }
        }
        group.addTask {
          for await _ in details {
            try checkAccount()
            try await onInsert(scope)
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

  static func observeSystem(_ messages: AsyncStream<RealtimeMessageV2>) async throws {
    // A postgres_changes failure need not close the channel or its socket.
    for await message in messages where message.status != .ok {
      throw SyncFailure.unavailable
    }
  }
}
