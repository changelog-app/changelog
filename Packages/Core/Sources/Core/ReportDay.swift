import Foundation

/// What one day says about the app itself: which parts were used, and how fast it was. Never what was logged, how
/// often, or when that day.
public struct ReportDay: Codable, Equatable, Sendable {
  public enum Feature: String, Codable, CaseIterable, Sendable {
    case trends, growth, ring, drawer, plus, widget, siri, sharing, estimate, backup
  }

  public enum Speed: String, Codable, CaseIterable, Sendable {
    case firstScreen = "first_screen"
    case drawerOpen = "drawer_open"
    case ringSave = "ring_save"
    case drawerSave = "drawer_save"
    case trendsOpen = "trends_open"
    /// Milliseconds late per second of scrolling. The others are milliseconds.
    case listScroll = "list_scroll"

    var step: Int { self == .listScroll ? 5 : 50 }
    /// Longer means the iPhone slept or the app was away in between.
    var limit: Int { self == .listScroll ? 1000 : 30_000 }
  }

  public enum LogSize: String, Codable, CaseIterable, Sendable {
    case under500 = "under_500"
    case under3000 = "under_3000"
    case more = "3000_or_more"

    public init(entries: Int) {
      self = entries < 500 ? .under500 : entries < 3000 ? .under3000 : .more
    }
  }

  public struct Time: Equatable, Sendable {
    public let speed: Speed
    /// The middle one of the day, and the longest.
    public let usual: Int
    public let slowest: Int
  }

  /// Enough for the middle of a day. More would only say how much was logged.
  static let kept = 100

  /// Midnight UTC of the calendar day on this iPhone, so it holds neither an hour nor a time zone.
  public let date: Date
  public private(set) var features: Set<Feature> = []
  public var logSize = LogSize.under500
  /// Stays on this iPhone: how many there are is how often something was logged.
  private var times: [String: [Int]] = [:]

  public init(_ now: Date, calendar: Calendar) { date = Self.date(of: now, calendar: calendar) }

  public static func date(of now: Date, calendar: Calendar) -> Date {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = .gmt
    var local = Calendar(identifier: .gregorian)
    local.timeZone = calendar.timeZone
    return utc.date(from: local.dateComponents([.year, .month, .day], from: now))
      ?? utc.startOfDay(for: now)
  }

  /// False if nothing changed, so nobody has to save it.
  public mutating func use(_ feature: Feature) -> Bool { features.insert(feature).inserted }

  public mutating func add(_ speed: Speed, _ value: Double) {
    guard value.isFinite, value >= 0, value <= Double(speed.limit) else { return }
    var all = times[speed.rawValue] ?? []
    guard all.count < Self.kept else { return }
    all.append(Int((value / Double(speed.step)).rounded()) * speed.step)
    times[speed.rawValue] = all
  }

  public var summary: [Time] {
    Speed.allCases.compactMap { speed in
      guard let all = times[speed.rawValue]?.sorted(), let slowest = all.last else { return nil }
      return Time(speed: speed, usual: all[(all.count - 1) / 2], slowest: slowest)
    }
  }
}
