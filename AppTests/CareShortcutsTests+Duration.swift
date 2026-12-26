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
}
