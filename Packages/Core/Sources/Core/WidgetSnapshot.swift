import Foundation

public struct WidgetSnapshot: Codable, Equatable, Sendable {
  public enum FeedKind: String, Codable, Sendable { case nursing, bottle }
  public enum RecentKind: String, Codable, Sendable { case nursing, bottle, diaper }

  public struct LastFeed: Codable, Equatable, Sendable {
    public let date: Date
    public let kind: FeedKind
    public let side: Side?
    /// Bottle volume in mL, regardless of display preference.
    public let amount: Double?
  }

  public struct Recent: Codable, Equatable, Sendable {
    public let date: Date
    public let kind: RecentKind
  }

  public struct Today: Codable, Equatable, Sendable {
    public let day: Date
    public fileprivate(set) var feeds = 0
    /// Total bottle volume in mL.
    public fileprivate(set) var bottleTotal = 0.0
    public fileprivate(set) var wet = 0
    public fileprivate(set) var dirty = 0
  }

  public let runningFeedStart: Date?
  public let lastFeedStart: Date?
  public let lastDiaper: Date?
  public let generatedAt: Date
  public let runningFeedSide: Side?
  public let lastFeed: LastFeed?
  public let nextFeedAround: Date?
  public let today: Today?
  public let recent: [Recent]?
  public let volumeUnit: VolumeUnit?
  public let practice: Bool?
  private static let recentLimit = 5

  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    runningFeedStart = try fields.decodeIfPresent(Date.self, forKey: .runningFeedStart)
    lastFeedStart = try fields.decodeIfPresent(Date.self, forKey: .lastFeedStart)
    lastDiaper = try fields.decodeIfPresent(Date.self, forKey: .lastDiaper)
    generatedAt = try fields.decode(Date.self, forKey: .generatedAt)
    runningFeedSide = try fields.decodeIfPresent(Side.self, forKey: .runningFeedSide)
    lastFeed = try fields.decodeIfPresent(LastFeed.self, forKey: .lastFeed)
    nextFeedAround = try fields.decodeIfPresent(Date.self, forKey: .nextFeedAround)
    today = try fields.decodeIfPresent(Today.self, forKey: .today)
    recent = try fields.decodeIfPresent([Recent].self, forKey: .recent).map {
      Array($0.prefix(Self.recentLimit))
    }
    volumeUnit = try fields.decodeIfPresent(VolumeUnit.self, forKey: .volumeUnit)
    practice = try fields.decodeIfPresent(Bool.self, forKey: .practice)
  }

  /// Membership practice publishes times only, including when reading older unlabeled files.
  public init(practiceSummary: Summary, generatedAt: Date) {
    self.init(
      practiceRunningFeedStart: practiceSummary.openNursing?.date,
      lastFeedStart: practiceSummary.lastFeedStart, lastDiaper: practiceSummary.lastDiaper?.date,
      generatedAt: generatedAt)
  }

  public init(
    practiceRunningFeedStart: Date?, lastFeedStart: Date?, lastDiaper: Date?, generatedAt: Date
  ) {
    self.runningFeedStart = practiceRunningFeedStart
    self.lastFeedStart = lastFeedStart
    self.lastDiaper = lastDiaper
    self.generatedAt = generatedAt
    practice = true
    runningFeedSide = nil
    lastFeed = nil
    nextFeedAround = nil
    today = nil
    recent = nil
    volumeUnit = nil
  }

  public init(
    summary: Summary, generatedAt: Date, intervalMinutes: Int = 0,
    volumeUnit: VolumeUnit = .milliliters, practice: Bool = false
  ) {
    runningFeedStart = summary.openNursing?.date
    runningFeedSide = summary.openSide
    lastFeedStart = summary.lastFeedStart
    lastDiaper = summary.lastDiaper?.date
    self.generatedAt = generatedAt
    self.volumeUnit = volumeUnit
    self.practice = practice
    if case .around(let date) = summary.nextFeedEstimate(intervalMinutes: intervalMinutes) {
      nextFeedAround = date
    } else {
      nextFeedAround = nil
    }

    let details = Self.details(summary: summary, date: generatedAt)
    today = details.today
    recent = details.recent
    lastFeed = details.lastFeed
  }

  private struct Details {
    let today: Today
    let recent: [Recent]
    let lastFeed: LastFeed?
  }

  private static func details(summary: Summary, date: Date) -> Details {
    let calendar = Calendar.current
    let day = calendar.dateInterval(of: .day, for: date)
    var totals = Today(day: calendar.startOfDay(for: date))
    var rows: [Recent] = []
    var latest: LastFeed?
    for entry in summary.entries {
      let date = entry.value.date
      let isToday = day.map { $0.start <= date && date < $0.end } ?? false
      let kind: RecentKind
      switch entry.value {
      case .nursing(_, _, let side):
        kind = .nursing
        if latest == nil && date == summary.lastFeedStart {
          latest = LastFeed(date: date, kind: .nursing, side: side, amount: nil)
        }
        if isToday { totals.feeds += 1 }
      case .bottle(_, let amount, _):
        kind = .bottle
        let milliliters = amount?.value(in: .milliliters)
        if latest == nil && date == summary.lastFeedStart {
          latest = LastFeed(date: date, kind: .bottle, side: nil, amount: milliliters)
        }
        if isToday {
          totals.feeds += 1
          totals.bottleTotal += milliliters ?? 0
        }
      case .diaper(_, let diaper):
        kind = .diaper
        if isToday {
          if diaper != .dirty { totals.wet += 1 }
          if diaper != .wet { totals.dirty += 1 }
        }
      case .growth, .note, .pump, .pumping: continue
      }

      // Timeline pins open sessions first. Recent rows use start times instead.
      let index = rows.firstIndex { $0.date < date } ?? rows.endIndex
      if index < recentLimit {
        rows.insert(Recent(date: date, kind: kind), at: index)
        if rows.count > recentLimit { rows.removeLast() }
      }
    }
    return Details(today: totals, recent: rows, lastFeed: latest)
  }

  public func today(on date: Date, calendar: Calendar = .current) -> Today? {
    // A changed time zone can invalidate the saved day boundary without a midnight rollover.
    guard let today, calendar.startOfDay(for: today.day) == today.day else { return nil }
    let day = calendar.startOfDay(for: date)
    return today.day == day ? today : Today(day: day)
  }
}
