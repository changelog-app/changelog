import Core
import Foundation
import Testing

struct EstimateBacktestTests {
  private enum Scenario: UInt64, CaseIterable {
    case rotatingOmissions, randomClusters, snacks, sparse, missedNights
  }

  private struct Generator: RandomNumberGenerator {
    var seed: UInt64

    mutating func next() -> UInt64 {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return seed
    }
  }

  private struct Point {
    let truth: Double
    let prediction: Double
    let fallback: Bool
  }

  private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }()

  private func checkPrevious(
    _ starts: [Int], against point: Point, scenario: Scenario, index: Int
  ) {
    let prior = LongGapReplayTests.previous(starts)
    // Verified all 3,999 anchors against a04ba70. Pin #458's output at the
    // only three anchors where #478 changed production from fallback to learned.
    if scenario == .rotatingOmissions && [676, 679, 681].contains(index) {
      #expect(prior.fallback)
      #expect(prior.minutes == 180)
    } else {
      #expect(prior.fallback == point.fallback)
      #expect(abs(prior.minutes - point.prediction) < 0.001)
    }
  }

  // Freeze: a131d73. Score at logged group starts against the next true group,
  // including omitted groups. Never expose later starts to the estimator.
  private func replay(_ scenario: Scenario) -> [Point] {
    var random = Generator(seed: 0x4530_1219 + scenario.rawValue)
    let epoch = Date(timeIntervalSince1970: 1_767_225_600)
    var points: [Point] = []
    for _ in 0..<16 {
      let pace = Int.random(in: 130...230, using: &random)
      var minute = Int.random(in: 0..<1440, using: &random)
      var journal: [CareEvent] = []
      var loggedStarts: [Int] = []
      for index in 0..<64 {
        let day = minute / 1440
        let hour = minute / 60 % 24
        var gap = pace + Int.random(in: -25...25, using: &random)
        var logged = true
        switch scenario {
        case .rotatingOmissions:
          let caregiver = (hour / 8 + day) % 2
          logged = caregiver != day / 2 % 2 || Int.random(in: 0..<3, using: &random) != 0
        case .randomClusters:
          if Int.random(in: 0..<5, using: &random) == 0 {
            gap = Int.random(in: 35...80, using: &random)
          }
        case .snacks: break
        case .sparse:
          logged = Int.random(in: 0..<4, using: &random) == 0
        case .missedNights:
          logged = hour >= 6 || day % 3 == 0
        }
        let now = epoch.addingTimeInterval(Double(minute * 60))
        minute += gap
        guard logged else { continue }
        journal.append(CareEvent(date: now, kind: .bottle(amount: nil)))
        let result = Summary(events: journal).nextFeedEstimate(
          preference: .automatic(fallbackMinutes: 180), now: now, calendar: calendar)
        guard case .around(let date) = result.estimate else {
          Issue.record("Missing prediction at group \(index)")
          continue
        }
        loggedStarts.append(minute - gap)
        let point = Point(
          truth: Double(gap), prediction: date.timeIntervalSince(now) / 60,
          fallback: result.basis == .learning)
        checkPrevious(loggedStarts, against: point, scenario: scenario, index: points.count)
        points.append(point)
        if scenario == .snacks && Bool.random(using: &random) {
          journal.append(CareEvent(date: now.addingTimeInterval(1200), kind: .bottle(amount: nil)))
        }
      }
    }
    return points
  }

  @Test func automaticBeatsPooledFixedAndStaysWithinThreeMinutes() throws {
    let intervals = Array(120...240)
    var pooled = intervals.map { _ in 0.0 }
    var automatic = 0.0
    for scenario in Scenario.allCases {
      let points = replay(scenario)
      let count = Double(points.count)
      let misses = points.map { abs($0.prediction - $0.truth) }.sorted()
      let mean = misses.reduce(0, +) / count
      let p90 = misses[Int(ceil(count * 0.9)) - 1]
      let fallback = Double(points.count(where: \.fallback)) / count
      let fixed = intervals.map { minutes in
        points.reduce(0.0) { $0 + abs($1.truth - Double(minutes)) } / count
      }
      let best = try #require(fixed.min())
      print(
        "\(scenario) n=\(points.count) mean=\(mean) p90=\(p90) "
          + "fallback=\(fallback) best=\(best) 3h=\(fixed[60])")
      #expect(mean <= best + 3)
      automatic += mean
      for index in intervals.indices { pooled[index] += fixed[index] }
    }
    let weight = Double(Scenario.allCases.count)
    let best = try #require(pooled.min())
    let index = try #require(pooled.firstIndex(of: best))
    print(
      "Pooled \(automatic / weight), best \(intervals[index]) min: \(best / weight), "
        + "3h: \(pooled[60] / weight)")
    #expect(automatic < pooled[60])
    #expect(automatic < best)
  }
}
