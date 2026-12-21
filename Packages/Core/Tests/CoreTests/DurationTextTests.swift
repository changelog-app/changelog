import Testing

@testable import Core

struct DurationTextTests {
  @Test(arguments: [
    (-1.0, "0min"), (0.0, "0min"), (59.0, "0min"), (60.0, "1min"), (3599.0, "59min"),
    (3600.0, "1h"), (3660.0, "1h 1min"), (9000.0, "2h 30min"), (86_400.0, "24h"),
    (90_300.0, "25h 5min"),
  ])
  func compact(seconds: Double, expected: String) {
    #expect(DurationText.compact(seconds: seconds) == expected)
  }

  @Test(arguments: [
    (0, "0 minutes"), (1, "1 minute"), (60, "1 hour"), (61, "1 hour 1 minute"),
    (125, "2 hours 5 minutes"),
  ])
  func spoken(minutes: Int, expected: String) {
    #expect(DurationText.spoken(minutes: minutes) == expected)
  }
}
