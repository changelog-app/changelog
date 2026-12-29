import Foundation
import Testing

@testable import Core

extension CareShortcutsTests {
  @Test(arguments: [(59.0, "Under 1 minute"), (60.0, "1 minute")])
  func stopRepliesUseCompletedDuration(seconds: TimeInterval, duration: String) async throws {
    try await Self.withEnvironment { env, _ in
      let start = Date(timeIntervalSinceReferenceDate: 1000)
      try await env.journal.append(CareEvent(date: start, kind: .nursingStart(side: nil)))
      let stop = start.addingTimeInterval(seconds)
      let timer = try await NursingTimer(env: env)
      #expect(
        await timer.stop(env: env, idle: "", now: { stop }) == "Nursing stopped. \(duration).")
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
