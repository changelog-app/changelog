import SwiftUI
import Testing

struct RunningFeedTimerTests {
  private static let start = Date(timeIntervalSince1970: 1_767_268_800)

  @Test(arguments: [
    (-5.0, "0m 0s"), (0, "0m 0s"), (59.9, "0m 59s"), (60, "1m 0s"), (3599, "59m 59s"),
    (3600, "1h 00m"), (3900, "1h 05m"),
  ])
  func countsFromTheStoredStart(elapsed: TimeInterval, shown: String) {
    let digits = RunningFeedTime(start: Self.start, now: Self.start + elapsed).digits
    #expect(
      "\(digits.first)\(digits.firstUnit) \(digits.second)\(digits.secondUnit)" == shown)
  }

  @Test(arguments: [(0.0, 1.0), (5.25, 0.75), (3600.5, 0.5), (-0.25, 0.25)])
  func ticksOnTheNextFullSecond(elapsed: TimeInterval, wait: TimeInterval) {
    #expect(
      RunningFeedTime.untilNextSecond(of: Self.start, at: Self.start + elapsed) == .seconds(wait))
  }

  @MainActor @Test func aTickNeverRebuildsTheTitle() async throws {
    var titles = 0
    var ticks = 0
    let timer = RunningFeedTimer(
      start: .now, title: "Nursing", started: "Started 2:32 PM.",
      now: { tick in
        ticks += 1
        return tick
      },
      header: {
        titles += 1
        return Text("Nursing")
      })
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 200))
    window.rootViewController = UIHostingController(rootView: timer)
    window.isHidden = false
    window.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(500))
    let (drawnTitles, firstTicks) = (titles, ticks)
    let clock = ContinuousClock()
    let limit = clock.now + .seconds(20)
    while ticks < firstTicks + 3, clock.now < limit { try await Task.sleep(for: .milliseconds(100)) }

    #expect(drawnTitles > 0)
    #expect(ticks >= firstTicks + 3)
    #expect(titles == drawnTitles)
  }
}
