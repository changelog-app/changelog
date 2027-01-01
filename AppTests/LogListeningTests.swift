import Core
import Foundation
import Supabase
import Testing

/// The live connection rings again after any end, so the phone never stays deaf.
struct LogListeningTests {
  @Test func disconnectAfterJoiningIsNoticed() async throws {
    let (statuses, next) = AsyncStream<RealtimeChannelStatus>.makeStream()
    for status in [RealtimeChannelStatus.unsubscribed, .subscribing, .subscribed, .unsubscribed] {
      next.yield(status)
    }
    next.finish()
    try await confirmation { joined in
      await #expect(throws: SyncFailure.unavailable) {
        try await EncryptedLogTransport.observe(statuses) { joined() }
      }
    }
  }

  @Test func replicationErrorAfterOKIsNoticed() async throws {
    func message(_ status: String) -> RealtimeMessageV2 {
      RealtimeMessageV2(
        joinRef: nil, ref: nil, topic: "realtime:fixture", event: "system",
        payload: ["extension": .string("postgres_changes"), "status": .string(status)])
    }
    let (healthy, first) = AsyncStream<RealtimeMessageV2>.makeStream()
    first.yield(message("ok"))
    first.finish()
    try await EncryptedLogTransport.observeSystem(healthy)
    let (broken, second) = AsyncStream<RealtimeMessageV2>.makeStream()
    for status in ["ok", "error"] { second.yield(message(status)) }
    second.finish()
    await #expect(throws: SyncFailure.unavailable) {
      try await EncryptedLogTransport.observeSystem(broken)
    }
  }
}
