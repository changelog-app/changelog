import Core
import Foundation
import Testing

struct LongGapReplayTests {
  // Count targets only (CHOP, Jaeger et al. 2023, Kent et al. 2006/2013).
  // Gap ranges and schedule shifts are synthetic, not feeding guidance.
  private enum Age: UInt64, CaseIterable {
    case fourWeeks, thirteenWeeks, oneToThreeMonths

    var dailyFeeds: ClosedRange<Double> {
      switch self {
      case .fourWeeks: 7...10
      case .thirteenWeeks: 5...7
      case .oneToThreeMonths: 6...8
      }
    }

    var daytime: ClosedRange<Int> {
      switch self {
      case .fourWeeks: 115...215
      case .thirteenWeeks: 145...285
      case .oneToThreeMonths: 110...250
      }
    }

    var overnight: ClosedRange<Int> {
      switch self {
      case .fourWeeks: 150...240
      case .thirteenWeeks: 300...420
      case .oneToThreeMonths: 180...330
      }
    }
  }

  private enum Logging: CaseIterable { case complete, rotating, missedNights, sparse }

  private struct Generator: RandomNumberGenerator {
    var seed: UInt64

    mutating func next() -> UInt64 {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return seed
    }
  }

  private struct Start {
    let minute: Int
    let gap: Int
    let logged: Bool
  }

  // Freeze: a04ba70. Same four days of truth across logging modes. Generate the
  // omission masks even for complete logs so they never change the schedule.
  private func journal(
    _ age: Age, changing: Bool, logging: Logging, random: inout Generator
  ) -> [Start] {
    let day = Int.random(in: age.daytime, using: &random)
    let night = Int.random(in: age.overnight, using: &random)
    let shift = Bool.random(using: &random) ? 30 : -30
    var minute = Int.random(in: 0..<day, using: &random)
    var starts: [Start] = []
    while minute < 4 * 1440 {
      let hour = minute / 60 % 24
      let date = minute / 1440
      let pace = (6..<21).contains(hour) ? day : night
      let gap =
        pace + (changing && date >= 2 ? shift : 0) + Int.random(in: -25...25, using: &random)
      let omit = Bool.random(using: &random)
      let sparse = Int.random(in: 0..<3, using: &random) == 0
      let logged =
        switch logging {
        case .complete: true
        case .rotating: (hour / 8 + date) % 2 != 0 || !omit
        case .missedNights: (6..<21).contains(hour) || date.isMultiple(of: 2)
        case .sparse: sparse
        }
      starts.append(Start(minute: minute, gap: gap, logged: logged))
      minute += gap
    }
    return starts
  }

  // #458 at c8045740, which looked back 48 hours. Replay starts are ordered, distinct and >= 30 min apart.
  static func previous(
    _ starts: [Int], windowHours: Int = 48, feedsPerDay: Int = 0
  ) -> (minutes: Double, fallback: Bool) {
    let anchor = starts.last!
    let window = starts.filter { anchor - $0 <= windowHours * 60 }
    let span = Double(anchor - window[0]) / 1440
    let need = max(6, Int((Double(feedsPerDay) * span).rounded(.up)))
    guard window.count >= need else { return (180, true) }
    func band(_ minute: Int) -> Int {
      switch minute / 60 % 24 {
      case 6..<17: 0
      case 17..<21: 1
      default: 2
      }
    }
    let pairs = zip(window, window.dropFirst())
    let overall = median(pairs.map { $1 - $0 })
    guard overall <= 270 else { return (180, true) }
    let matching = pairs.filter { band($0.0) == band(anchor) }.map { $1 - $0 }
    return (matching.count >= 3 ? (overall + 2 * median(matching)) / 3 : overall, false)
  }

  private static func median(_ values: [Int]) -> Double {
    let sorted = values.sorted()
    return Double(sorted[(values.count - 1) / 2] + sorted[values.count / 2]) / 2
  }

  private struct Score {
    var errors: [Double] = []
    var fallbacks = 0
    var count: Double { Double(errors.count) }
    var mae: Double { errors.reduce(0, +) / count }
    var metrics: String {
      let p90 = errors.sorted()[Int(ceil(count * 0.9)) - 1]
      let coverage = Double(errors.count { $0 <= 30 }) / count
      return String(
        format: "%.1f/%.1f/%.1f/%.1f", mae, p90, coverage * 100, Double(fallbacks) * 100 / count)
    }

    mutating func add(_ minutes: Double, truth: Int, fallback: Bool = false) {
      errors.append(abs(minutes - Double(truth)))
      if fallback { fallbacks += 1 }
    }
  }

  private struct Replay {
    var truth: [Int] = []
    var current = Score()
    var old = Score()
    var fitted = Score()
  }

  private func replay(_ age: Age, changing: Bool, logging: Logging) -> Replay {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    var random = Generator(seed: 0x4780_1220 + age.rawValue * 2 + (changing ? 1 : 0))
    var scores = Replay()
    var feeds = 0
    for _ in 0..<32 {
      let starts = journal(age, changing: changing, logging: logging, random: &random)
      feeds += starts.count
      let logged = starts.filter(\.logged)
      let training = logged.prefix { $0.minute < 2880 }.map(\.minute)
      let gaps = zip(training, training.dropFirst()).map { $1 - $0 }
      // Nearest whole-minute median minimizes absolute error on logged gaps.
      let fit = gaps.isEmpty ? 180 : Self.median(gaps).rounded()
      var events: [CareEvent] = []
      var minutes: [Int] = []
      for start in logged {
        let now = Date(timeIntervalSinceReferenceDate: Double(start.minute * 60))
        events.append(CareEvent(date: now, kind: .bottle(amount: nil)))
        minutes.append(start.minute)
        guard start.minute >= 2880 else { continue }
        let result = Summary(events: events).nextFeedEstimate(
          preference: .automatic(fallbackMinutes: 180), now: now, calendar: calendar)
        guard case .around(let date) = result.estimate else {
          Issue.record("Missing prediction")
          continue
        }
        let prior = Self.previous(minutes)
        scores.truth.append(start.gap)
        scores.current.add(
          date.timeIntervalSince(now) / 60, truth: start.gap,
          fallback: result.basis == .learning)
        scores.old.add(prior.minutes, truth: start.gap, fallback: prior.fallback)
        scores.fitted.add(fit, truth: start.gap, fallback: gaps.isEmpty)
      }
    }
    #expect(age.dailyFeeds.contains(Double(feeds) / (32 * 4)))
    return scores
  }

  @Test func heldOutLongGaps() throws {
    let intervals = Array(120...240)
    var pooled = intervals.map { _ in 0.0 }
    var automatic = 0.0
    var oracle = 0.0
    var reference = 0.0
    var scenarios = 0.0
    for age in Age.allCases {
      for changing in [false, true] {
        for logging in Logging.allCases {
          let scores = replay(age, changing: changing, logging: logging)
          let truth = scores.truth
          let current = scores.current
          let old = scores.old
          let fitted = scores.fitted
          try #require(!truth.isEmpty)
          let fixed = intervals.map { interval in
            Double(truth.reduce(0) { $0 + abs($1 - interval) }) / current.count
          }
          let best = try #require(fixed.min())
          let name = "\(age) \(changing ? "changing" : "stable") \(logging)"
          print(
            "\(name) n=\(truth.count) MAE/P90/within30%/fallback% \(current.metrics) "
              + "#458 \(old.metrics) fit \(fitted.metrics) "
              + String(format: "3h %.1f best %.1f", fixed[60], best))
          // Owner, 2026-12-29: with 72 hours, this one case may be up to 7 minutes worse.
          let accepted = age == .fourWeeks && changing && logging == .sparse
          if logging != .complete {
            #expect(current.mae <= old.mae + (accepted ? 7 : 3), "\(name)")
          }
          for index in intervals.indices { pooled[index] += fixed[index] }
          automatic += current.mae
          oracle += best
          reference += fitted.mae
          scenarios += 1
        }
      }
    }
    let best = try #require(pooled.min())
    print(
      "Equal scenarios: Automatic \(automatic / scenarios), fit \(reference / scenarios), "
        + "3h \(pooled[60] / scenarios), common \(best / scenarios), scenario-best \(oracle / scenarios)"
    )
    #expect(automatic < pooled[60])
    #expect(automatic < best)
    #expect(automatic < oracle)
  }
}
