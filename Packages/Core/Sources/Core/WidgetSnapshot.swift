import Foundation

public struct WidgetSnapshot: Codable, Equatable, Sendable {
  public let runningFeedStart: Date?
  public let lastFeedStart: Date?
  public let lastDiaper: Date?
  public let generatedAt: Date

  public init(summary: Summary, generatedAt: Date) {
    runningFeedStart = summary.openNursing?.date
    lastFeedStart = summary.lastFeedStart
    lastDiaper = summary.lastDiaper?.date
    self.generatedAt = generatedAt
  }
}
