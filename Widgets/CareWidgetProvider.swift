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

  var retryDate: Date? {
    guard case .unavailable = content else { return nil }
    return date.addingTimeInterval(15 * 60)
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
    completion(.init(entries: [entry], policy: entry.retryDate.map { .after($0) } ?? .never))
  }

  func entry(isPreview: Bool, now: Date = .now) -> CareWidgetEntry {
    if isPreview {
      let sample = Core.Summary(events: [
        CareEvent(date: now.addingTimeInterval(-8 * 60), kind: .nursingStart(side: nil)),
        CareEvent(date: now.addingTimeInterval(-45 * 60), kind: .diaper(.wet)),
      ])
      return CareWidgetEntry(
        date: now, content: .ready(WidgetSnapshot(summary: sample, generatedAt: now)))
    }

    do {
      guard let snapshot = try read(),
        snapshot.runningFeedStart != nil || snapshot.lastFeedStart != nil
          || snapshot.lastDiaper != nil
      else { return CareWidgetEntry(date: now, content: .empty) }
      return CareWidgetEntry(date: now, content: .ready(snapshot))
    } catch {
      return CareWidgetEntry(date: now, content: .unavailable)
    }
  }
}
