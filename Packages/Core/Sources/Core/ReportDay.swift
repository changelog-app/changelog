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

  /// What ran that day. By the time the day is sent, a newer app can be installed.
  public struct Version: Codable, Equatable, Sendable {
    public let app: String
    public let system: String

    public init(app: String, system: String) { (self.app, self.system) = (app, system) }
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
  public let version: Version
  public private(set) var features: Set<Feature> = []
  /// Counted the same day already, before the update.
  private var counted: Set<Feature> = []
  /// Nil on a day when only a widget or Siri was used.
  public var logSize: LogSize?
  /// Stays on this iPhone: how many there are is how often something was logged.
  private var times: [String: [Int]] = [:]

  public init(_ now: Date, calendar: Calendar, version: Version) {
    date = Self.date(of: now, calendar: calendar)
    self.version = version
  }

  /// This day goes on, or a new one starts: with the date, or with an update.
  public func next(_ now: Date, calendar: Calendar, version: Version) -> ReportDay? {
    var next = ReportDay(now, calendar: calendar, version: version)
    guard next.date == date else { return next }
    guard version != self.version else { return nil }
    next.counted = counted.union(features)
    return next
  }

  public static func date(of now: Date, calendar: Calendar) -> Date {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = .gmt
    var local = Calendar(identifier: .gregorian)
    local.timeZone = calendar.timeZone
    return utc.date(from: local.dateComponents([.year, .month, .day], from: now))
      ?? utc.startOfDay(for: now)
  }

  /// False if nothing changed, so nobody has to save it.
  public mutating func use(_ feature: Feature) -> Bool {
    !counted.contains(feature) && features.insert(feature).inserted
  }

  public mutating func add(_ speed: Speed, _ value: Double) {
    guard value.isFinite, value >= 0, value <= Double(speed.limit) else { return }
    let rounded = Int((value / Double(speed.step)).rounded()) * speed.step
    var all = times[speed.rawValue] ?? []
    if all.count < Self.kept {
      all.append(rounded)
    } else if let slowest = all.indices.max(by: { all[$0] < all[$1] }), all[slowest] < rounded {
      all[slowest] = rounded
    }
    times[speed.rawValue] = all
  }

  public var summary: [Time] {
    Speed.allCases.compactMap { speed in
      guard let all = times[speed.rawValue]?.sorted(), let slowest = all.last else { return nil }
      return Time(speed: speed, usual: all[(all.count - 1) / 2], slowest: slowest)
    }
  }
}
