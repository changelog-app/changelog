import Core
import Foundation
import Testing

#if DEBUG
  extension PracticeLiveSyncTests {
    @Test func practiceFeedSavesReportTheirLockScreenTimer() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      // No reconcile runs here, so every timer save finds no ActivityKit request.
      let live = PracticeLiveSync(
        timerResult: { await FeedTimers.startResult(after: $0, in: $1) },
        makeTransport: { _, _ in probe })
      // `PracticeLiveSync` holds the flow weakly; keep it for the whole test.
      let flow = try await launch(
        live, scope: SyncScope(accountID: UUID(), logID: UUID()), directory: directory, probe: probe
      )
      defer { withExtendedLifetime(flow) {} }
      let none = "This iPhone didn’t request a Lock Screen timer."
      #expect(await live.addPracticeEntry() == "Wet diaper saved on this iPhone.")
      let started = await live.addPracticeTimer(.nursingStart(side: nil))
      #expect(started == "Practice feed started. \(none)")
      let start = try #require(Timeline(events: live.entries).openSessions.first)
      #expect(
        await live.addPracticeTimer(.nursingStop(startID: start.id)) == "Practice feed stopped.")
      let stop = try #require(live.entries.first { $0.kind == .nursingStop(startID: start.id) })
      let resumed = await live.addPracticeTimer(.stopUndone(stopID: stop.id))
      #expect(resumed == "Practice feed resumed. \(none)")
      await live.stop()
    }
  }
#endif
