import Foundation
import Testing

@testable import Core

extension CareShortcutsTests {
  @Test(arguments: [(59.0, "Under 1 minute"), (60.0, "1 minute")])
  func stopRepliesUseCompletedDuration(seconds: TimeInterval, duration: String) async throws {
    try await Self.withEnvironment { env, _ in
      let start = Date(timeIntervalSinceReferenceDate: 1000)
      try await env.journal.append(CareEvent(date: start, kind: .nursingStart(side: nil)))
      try await env.journal.append(CareEvent(date: start, kind: .pumpStart))
      let stop = start.addingTimeInterval(seconds)
      let timers = try await TimerStops(env: env)
      #expect(
        await timers.stop(.nursing, env: env, now: { stop }) == "Nursing stopped. \(duration).")
      #expect(
        await timers.stop(.pumping, env: env, now: { stop })
          == "Pumping stopped. \(duration). Add the amount in Changelog.")
    }
  }

  @Test func lastFeedReplyReadsBothSidesAndKeepsEndAge() async throws {
    try await Self.withEnvironment { env, _ in
      let end = Date().addingTimeInterval(-210)
      let start = CareEvent(date: end.addingTimeInterval(-1080), kind: .nursingStart(side: .left))
      let events = [
        start,
        CareEvent(
          date: end.addingTimeInterval(-480), kind: .nursingSwitch(startID: start.id, side: .right)),
        CareEvent(date: end, kind: .nursingStop(startID: start.id)),
      ]
      for event in events { try await env.journal.append(event) }

      let answer = await LastFeedIntent().reply(env: env)
      #expect(
        answer.hasPrefix(
          "Nursing, both sides, 18 minutes total. Left 10 minutes. Right 8 minutes. Ended "))
      #expect(answer.hasSuffix(" minutes ago."))
      #expect(try await env.journal.load() == events)
    }
  }
}
