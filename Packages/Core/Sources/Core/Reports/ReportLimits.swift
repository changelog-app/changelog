import Foundation

/// How often the same failure becomes a report of its own. Each launch can bring it again, so the iPhone keeps this.
/// Sentry's free plan takes 5,000 a month from everyone together.
public struct ReportLimits: Codable, Equatable, Sendable {
  private struct Failure: Codable, Equatable, Sendable {
    var sent = 0
    var last: Date
    /// Since the last report.
    var held = 0
  }

  static let sameADay = 3
  static let allADay = 20
  static let pause: TimeInterval = 600

  private var day = 0
  private var sent = 0
  private var failures: [String: Failure] = [:]

  public init() {}

  /// - Returns: How often it happened since the last report about it, this time included. Nil: not now.
  public mutating func take(_ failure: String, at now: Date) -> Int? {
    let today = Int((now.timeIntervalSince1970 / 86_400).rounded(.down))
    if today != day { (day, sent, failures) = (today, 0, [:]) }
    var this = failures[failure] ?? Failure(last: .distantPast)
    // A clock set back must not hold a report forever.
    let waited = abs(now.timeIntervalSince(this.last)) >= Self.pause
    guard this.sent < Self.sameADay, sent < Self.allADay, waited else {
      this.held += 1
      failures[failure] = this
      return nil
    }
    let times = this.held + 1
    sent += 1
    failures[failure] = Failure(sent: this.sent + 1, last: now)
    return times
  }
}

/// How often the same small thing goes out. Only in memory.
public struct ReportPace: Sendable {
  let aMinute: Int
  let anHour: Int
  private var times: [String: [Date]] = [:]

  public init(aMinute: Int, anHour: Int) { (self.aMinute, self.anHour) = (aMinute, anHour) }

  public mutating func take(_ name: String, at now: Date) -> Bool {
    var recent = (times[name] ?? []).filter { abs(now.timeIntervalSince($0)) < 3600 }
    defer { times[name] = recent }
    guard recent.count < anHour,
      recent.count(where: { abs(now.timeIntervalSince($0)) < 60 }) < aMinute
    else { return false }
    recent.append(now)
    return true
  }
}
