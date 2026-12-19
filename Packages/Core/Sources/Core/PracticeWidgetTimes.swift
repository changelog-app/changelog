import Foundation

/// A successful empty summary can remove every time from the previous snapshot.
public struct PracticeWidgetTimes: Decodable, Equatable, Sendable {
  public let lastFeed: Int64?
  public let lastDiaper: Int64?
  public let nursingSince: Int64?
  public let updatedAt: Int64

  private enum CodingKeys: String, CodingKey {
    case lastFeed = "last_feed_at_ms"
    case lastDiaper = "last_diaper_at_ms"
    case nursingSince = "nursing_since_ms"
    case updatedAt = "updated_at_ms"
  }

  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    lastFeed = try fields.decode(Int64?.self, forKey: .lastFeed)
    lastDiaper = try fields.decode(Int64?.self, forKey: .lastDiaper)
    nursingSince = try fields.decode(Int64?.self, forKey: .nursingSince)
    updatedAt = try fields.decode(Int64.self, forKey: .updatedAt)
  }

  private var snapshot: WidgetSnapshot {
    func date(_ milliseconds: Int64) -> Date {
      Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
    return WidgetSnapshot(
      practiceRunningFeedStart: nursingSince.map(date), lastFeedStart: lastFeed.map(date),
      lastDiaper: lastDiaper.map(date), generatedAt: date(updatedAt))
  }

  public static func choose(
    server: Self?, fallback: WidgetSnapshot?, hasPendingUploads: Bool
  ) -> WidgetSnapshot? {
    if !hasPendingUploads, let server { return server.snapshot }
    guard let fallback, fallback.practice == true else { return nil }
    return WidgetSnapshot(
      practiceRunningFeedStart: fallback.runningFeedStart, lastFeedStart: fallback.lastFeedStart,
      lastDiaper: fallback.lastDiaper, generatedAt: fallback.generatedAt)
  }
}
