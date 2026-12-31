import Foundation
import Testing

@testable import Core

typealias HLC = CareEvent.HLC

struct HybridClockTests {
  @Test func localTicksNeverMoveBackward() {
    var clock = HybridClock(last: HLC(wall: 1_000, counter: 4))
    #expect(clock.tick(nowMs: 1_000) == HLC(wall: 1_000, counter: 5))
    #expect(clock.tick(nowMs: 900) == HLC(wall: 1_000, counter: 6))
    #expect(clock.tick(nowMs: 1_001) == HLC(wall: 1_001, counter: 0))
    #expect(clock.last == HLC(wall: 1_001, counter: 0))
  }

  @Test(arguments: [
    // (last, remote, nowMs, expected): one row per §3.2 receive branch.
    (HLC(wall: 50, counter: 2), HLC(wall: 50, counter: 7), Int64(40), HLC(wall: 50, counter: 8)),
    (HLC(wall: 50, counter: 2), HLC(wall: 30, counter: 9), Int64(40), HLC(wall: 50, counter: 3)),
    (HLC(wall: 30, counter: 9), HLC(wall: 50, counter: 2), Int64(40), HLC(wall: 50, counter: 3)),
    (HLC(wall: 30, counter: 9), HLC(wall: 35, counter: 4), Int64(40), HLC(wall: 40, counter: 0)),
  ])
  func receiveFollowsEachBranch(last: HLC, remote: HLC, nowMs: Int64, expected: HLC) {
    var clock = HybridClock(last: last)
    clock.receive(remote, nowMs: nowMs)
    #expect(clock.last == expected)
  }

  @Test func fullCounterGoesOnInTheNextMillisecond() {
    let full = HybridClock.maxCounter
    #expect(full == 2_147_483_647)
    var clock = HybridClock(last: HLC(wall: 50, counter: full - 1))
    #expect(clock.tick(nowMs: 40) == HLC(wall: 50, counter: full))
    #expect(clock.tick(nowMs: 40) == HLC(wall: 51, counter: 0))
    #expect(clock.tick(nowMs: 51) == HLC(wall: 51, counter: 1))
  }

  @Test(arguments: [HybridClock.maxCounter, .max])
  func fullCounterEndsInEachReceiveBranch(full: Int64) {
    let low = HLC(wall: 50, counter: 2)
    let high = HLC(wall: 50, counter: full)
    let older = HLC(wall: 30, counter: full)
    let next = HLC(wall: 51, counter: 0)
    for (last, remote, expected) in [
      (high, low, next), (low, high, next), (high, high, next), (high, older, next),
      (older, high, next), (older, older, HLC(wall: 40, counter: 0)),
    ] {
      var clock = HybridClock(last: last)
      clock.receive(remote, nowMs: 40)
      #expect(clock.last == expected)
    }
  }

  @Test func theEndOfTimeDoesNotTrap() {
    let end = HLC(wall: .max, counter: .max)
    let last = HLC(wall: .max, counter: HybridClock.maxCounter)
    var clock = HybridClock(last: end)
    #expect(clock.tick(nowMs: .max) == last)
    clock.receive(end, nowMs: .max)
    #expect(clock.last == last)
    clock.receive(HLC(wall: 1, counter: .max), nowMs: 1)
    #expect(clock.last == last)
  }

  @Test func remoteStampMoreThanADayAheadIsQuarantined() {
    let now: Int64 = 1_767_583_560_000
    let edge = HLC(wall: now + HybridClock.quarantineMs, counter: 3)
    let ahead = HLC(wall: edge.wall + 1, counter: 0)
    #expect(!HybridClock.isQuarantined(edge, nowMs: now))
    #expect(HybridClock.isQuarantined(ahead, nowMs: now))
    #expect(!HybridClock.isQuarantined(ahead, nowMs: now + 1))

    var clock = HybridClock(last: HLC(wall: now, counter: 1))
    clock.receive(ahead, nowMs: now)
    #expect(clock.last == HLC(wall: now, counter: 1))
    clock.receive(edge, nowMs: now)
    #expect(clock.last == HLC(wall: edge.wall, counter: 4))
  }

  @Test func orderBreaksTiesByLowercaseID() throws {
    let low = try #require(UUID(uuidString: "0A000000-0000-4000-8000-000000000001"))
    let high = try #require(UUID(uuidString: "B0000000-0000-4000-8000-000000000001"))
    let stamp = HLC(wall: 10, counter: 1)
    #expect(HybridClock.precedes((stamp, low), (stamp, high)))
    #expect(!HybridClock.precedes((stamp, high), (stamp, low)))
    #expect(HybridClock.precedes((HLC(wall: 10, counter: 0), high), (stamp, low)))
    #expect(HybridClock.precedes((stamp, high), (HLC(wall: 11, counter: 0), low)))
  }
}
