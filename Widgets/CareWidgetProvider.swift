import Core
import Foundation
import WidgetKit

struct CareWidgetEntry: WidgetKit.TimelineEntry {
  enum Content {
    case empty, unavailable
    case ready(WidgetSnapshot)
  }

  let date: Date
  let content: Content

  var isEmptyPractice: Bool {
    guard case .ready(let snapshot) = content, snapshot.practice == true else { return false }
    return snapshot.runningFeedStart == nil && snapshot.lastFeedStart == nil
      && snapshot.lastDiaper == nil
  }

  var retryDate: Date? {
    guard case .unavailable = content else { return nil }
    return date.addingTimeInterval(15 * 60)
  }

  var timeline: WidgetKit.Timeline<Self> {
    guard case .ready = content, !isEmptyPractice else {
      return .init(entries: [self], policy: retryDate.map { .after($0) } ?? .never)
    }
    let minute = floor(date.timeIntervalSinceReferenceDate / 60) * 60
    let entries =
      [self]
      + (1...180).map { offset in
        Self(
          date: Date(timeIntervalSinceReferenceDate: minute + Double(offset * 60)), content: content
        )
      }
    return .init(entries: entries, policy: .after(date.addingTimeInterval(60 * 60)))
  }
}

struct CareWidgetProvider: TimelineProvider {
  let read: @Sendable () throws -> WidgetSnapshot?

  init(read: @escaping @Sendable () throws -> WidgetSnapshot? = CareWidgetFile.read) {
    self.read = read
  }

  func placeholder(in context: Context) -> CareWidgetEntry {
    entry(isPreview: true)
  }

  func getSnapshot(in context: Context, completion: @escaping (CareWidgetEntry) -> Void) {
    completion(entry(isPreview: context.isPreview))
  }

  func getTimeline(
    in context: Context, completion: @escaping (WidgetKit.Timeline<CareWidgetEntry>) -> Void
  ) {
    let entry = entry(isPreview: context.isPreview)
    completion(entry.timeline)
  }

  func entry(isPreview: Bool, now: Date = .now) -> CareWidgetEntry {
    if isPreview {
      let sample = Core.Summary(events: [
        CareEvent(date: now.addingTimeInterval(-8 * 60), kind: .nursingStart(side: .left)),
        CareEvent(date: now.addingTimeInterval(-45 * 60), kind: .diaper(.wet)),
        CareEvent(
          date: now.addingTimeInterval(-95 * 60),
          kind: .bottle(amount: Volume(value: 90, unit: .milliliters))),
        CareEvent(date: now.addingTimeInterval(-130 * 60), kind: .diaper(.mixed)),
        CareEvent(
          date: now.addingTimeInterval(-215 * 60),
          kind: .bottle(amount: Volume(value: 60, unit: .milliliters))),
      ])
      return CareWidgetEntry(
        date: now, content: .ready(WidgetSnapshot(summary: sample, generatedAt: now)))
    }

    do {
      guard let snapshot = try read() else { return CareWidgetEntry(date: now, content: .empty) }
      let dates = [snapshot.runningFeedStart, snapshot.lastFeedStart, snapshot.lastDiaper]
      if dates.allSatisfy({ $0 == nil }) && snapshot.practice != true {
        return CareWidgetEntry(date: now, content: .empty)
      }
      return CareWidgetEntry(date: now, content: .ready(snapshot))
    } catch {
      return CareWidgetEntry(date: now, content: .unavailable)
    }
  }
}
