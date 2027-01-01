import Core
import Foundation
import Supabase

/// Rings when the log has a new upload. What arrives here is never read: a catch-up reads it all.
extension EncryptedLogTransport {
  static func ear(
    client: SupabaseClient, scope: SyncScope
  ) -> @Sendable (Heard) async throws -> Void {
    { heard in try await listen(client, scope, heard) }
  }

  private static func checkAccount(_ client: SupabaseClient, _ scope: SyncScope) throws {
    try Task.checkCancellation()
    guard !PhoneErase.blocked else { throw CancellationError() }
    guard client.auth.currentUser?.id == scope.accountID else { throw SyncFailure.authentication }
  }

  private static func listen(
    _ client: SupabaseClient, _ scope: SyncScope, _ heard: Heard
  ) async throws {
    try checkAccount(client, scope)
    // A replacement session must not reuse a channel still tearing down.
    let channel = client.channel("log-uploads-\(UUID().uuidString)")
    let changes = channel.postgresChange(
      InsertAction.self, schema: "public", table: "uploads",
      filter: .eq("log_id", value: scope.logID.uuidString.lowercased()))
    let statuses = channel.statusChange
    let system = channel.system()
    do {
      try await channel.subscribeWithError()
      let socket = client.realtimeV2.statusChange
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { try await observeSystem(system) }
        group.addTask {
          try await observe(statuses) {
            try checkAccount(client, scope)
            try await heard.subscribed()
          }
        }
        group.addTask {
          // A socket outage may not reset the channel until the next successful reconnect.
          for await status in socket where status != .connected {
            throw SyncFailure.unavailable
          }
        }
        group.addTask {
          for await _ in changes {
            try checkAccount(client, scope)
            try await heard.upload()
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

  static func observeSystem(_ messages: AsyncStream<RealtimeMessageV2>) async throws {
    // A postgres_changes failure need not close the channel or its socket.
    for await message in messages where message.status != .ok {
      throw SyncFailure.unavailable
    }
  }
}
