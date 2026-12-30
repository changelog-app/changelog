import Foundation

public struct FeedEstimateExplanation: Equatable, Sendable {
  public enum Band: Equatable, Sendable { case day, evening, overnight }

  public enum LearningReason: Equatable, Sendable {
    case tooFewFeeds(count: Int, need: Int)
    case longGapsTooFewFeeds(count: Int, need: Int)
    case longGapsTooFewDaytimeGaps(count: Int, need: Int)
    case longGapsDaytimeTooLong(cutoff: TimeInterval)
  }

  public struct Gap: Equatable, Sendable {
    public let duration: TimeInterval
    public let countsForBand: Bool
  }

  public internal(set) var countedStarts: [Date] = []
  public internal(set) var latestStart: Date?
  public internal(set) var anchor: Date?
  public internal(set) var mergedStartCount = 0
  public internal(set) var gaps: [Gap] = []
  public internal(set) var overallMedian: TimeInterval?
  public internal(set) var longGapCutoff: TimeInterval?
  public internal(set) var band: Band?
  public internal(set) var bandGapCount = 0
  public internal(set) var bandMedian: TimeInterval?
  public internal(set) var interval: TimeInterval?
  public internal(set) var fallbackMinutes: Int?
  public internal(set) var fixedMinutes: Int?
  public internal(set) var learningReason: LearningReason?

  /// The gap the estimate adds to its anchor, whichever source it came from.
  public var gap: TimeInterval? {
    interval ?? (fixedMinutes ?? fallbackMinutes).map { Double($0) * 60 }
  }
}
