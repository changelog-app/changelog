import Foundation
import Testing

struct FeedTimerFormatTests {
  private let english = Locale(identifier: "en_US")

  @Test func liveStyleTicksOnlyAtWholeMinutes() {
    let style = FeedTimerFormat.style(spoken: false).locale(english)
    #expect(style.format(.seconds(59)) == "0m")
    #expect(style.discreteInput(after: .seconds(59)) == .seconds(60))
    #expect(style.format(.seconds(60)) == "1m")
    #expect(style.format(.seconds(7_200)) == "2h")
    #expect(style.format(.seconds(9_000)) == "2h 30m")
    let speech = FeedTimerFormat.style(spoken: true).locale(english)
    #expect(speech.format(.seconds(9_059)) == "2 hours, 30 minutes")
  }

  @Test func freezesAtRecordedEndAndClampsClockSkew() {
    let ended = FeedTimerFormat(state: .init(startedAtMs: 1_234, endedAtMs: 61_234))
    #expect(ended.frozen == .seconds(60))
    let skew = FeedTimerFormat(state: .init(startedAtMs: 5, endedAtMs: 1))
    #expect(skew.frozen == .zero)
    #expect(!ended.confirmsSwitch(isStale: true, now: ended.start))
  }

  @Test func naturalThreeHourStalenessNeverConfirmsASwitch() {
    let running = FeedTimerFormat(state: .init(startedAtMs: 1_234, endedAtMs: nil))
    #expect(running.frozen == nil)
    #expect(!running.confirmsSwitch(isStale: false, now: running.start))
    #expect(running.confirmsSwitch(isStale: true, now: running.start.addingTimeInterval(10_799)))
    #expect(!running.confirmsSwitch(isStale: true, now: running.start.addingTimeInterval(10_800)))
  }
}
