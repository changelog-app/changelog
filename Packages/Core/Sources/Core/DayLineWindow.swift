import Foundation

public struct DayLineWindow: Sendable {
  public let start: Date
  public let end: Date

  public init(now: Date, quickLog: Bool = false) {
    start = now - (quickLog ? 3 : 12) * 3600
    end = now + (quickLog ? 30 : 120) * 60
  }

  public func fraction(for date: Date) -> Double {
    min(1, max(0, date.timeIntervalSince(start) / end.timeIntervalSince(start)))
  }

  public static func lanes(
    _ marks: [WidgetSnapshot.Mark]
  ) -> (feeds: [WidgetSnapshot.Mark], diapers: [WidgetSnapshot.Mark]) {
    var feeds: [WidgetSnapshot.Mark] = []
    var diapers: [WidgetSnapshot.Mark] = []
    for mark in marks {
      if mark.kind == .diaper { diapers.append(mark) } else { feeds.append(mark) }
    }
    return (feeds, diapers)
  }

  public func showsEstimate(_ date: Date, running: Date?) -> Bool {
    running == nil && (start...end).contains(date)
  }

  /// Reserve the full “now” label first. Place hours from left to right without scaling them.
  public static func hourLabelLeft(
    center: Double, width: Double, plotWidth: Double, nowFrame: ClosedRange<Double>,
    previousEdge: Double
  ) -> Double? {
    let gap = 4.0
    let left = min(max(0, center - width / 2), plotWidth - width)
    guard width <= plotWidth, left >= previousEdge + gap,
      left + width + gap <= nowFrame.lowerBound || left >= nowFrame.upperBound + gap
    else { return nil }
    return left
  }

  public struct PlotLabels: Sendable {
    public let now: ClosedRange<Double>?
    public let hours: [Int: ClosedRange<Double>]
  }

  /// Lay out the Canvas labels using their measured widths. Keep the “now” label before hour ticks.
  public static func plotLabels(
    nowCenter: Double, nowWidth: Double, hours: [(center: Double, width: Double)], plotWidth: Double
  ) -> PlotLabels {
    guard nowWidth <= plotWidth else { return PlotLabels(now: nil, hours: [:]) }
    let left = min(max(0, nowCenter - nowWidth / 2), plotWidth - nowWidth)
    let now = left...(left + nowWidth)
    var placed: [Int: ClosedRange<Double>] = [:]
    var previousEdge = -Double.infinity
    for (index, label) in hours.enumerated() {
      guard
        let left = hourLabelLeft(
          center: label.center, width: label.width, plotWidth: plotWidth, nowFrame: now,
          previousEdge: previousEdge)
      else { continue }
      previousEdge = left + label.width
      placed[index] = left...previousEdge
    }
    return PlotLabels(now: now, hours: placed)
  }

  public struct Cluster: Equatable, Sendable {
    public let mark: WidgetSnapshot.Mark
    public let count: Int
    public let fraction: Double
  }

  /// Group adjacent marks in one lane. The newest mark represents each cluster.
  public func clusters(_ marks: [WidgetSnapshot.Mark], width: Double, chip: Double) -> [Cluster] {
    let lane = marks.sorted { $0.date < $1.date }
    let duration = end.timeIntervalSince(start)
    var result: [Cluster] = []
    var index = 0
    while index < lane.count {
      let first = index
      var sum = fraction(for: lane[index].date)
      index += 1
      while index < lane.count {
        let gap = lane[index].date.timeIntervalSince(lane[index - 1].date)
        guard gap * width < 0.9 * chip * duration else { break }
        sum += fraction(for: lane[index].date)
        index += 1
      }
      let count = index - first
      result.append(Cluster(mark: lane[index - 1], count: count, fraction: sum / Double(count)))
    }
    return result
  }

  public static func hero(since date: Date, now: Date, running: Bool) -> String {
    let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
    if minutes == 0 && !running { return "just now" }
    if minutes < 60 { return "\(minutes)m" }
    let remainder = minutes % 60
    return "\(minutes / 60)h \(remainder < 10 ? "0" : "")\(remainder)m"
  }

  public static func heroForms(since date: Date, now: Date, running: Bool) -> [String] {
    let full = hero(since: date, now: now, running: running)
    if let end = full.firstIndex(of: " "), full[..<end].hasSuffix("h") {
      return [full, String(full[..<end])]
    }
    return [full]
  }
}
