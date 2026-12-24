#if DEBUG
  import Core
  import SwiftUI
  import WidgetKit

  #Preview(as: .accessoryRectangular) {
    NextFeedWidget()
  } timeline: {
    let now = Calendar.current.date(bySettingHour: 16, minute: 15, second: 0, of: .now) ?? .now
    let feed = CareEvent(date: now - 125 * 60, kind: .bottle(amount: nil))
    CareWidgetEntry(date: now, content: .ready(SyntheticWidget.idle.snapshot(now: now)))
    CareWidgetEntry(date: now, content: .ready(SyntheticWidget.running.snapshot(now: now)))
    CareWidgetEntry(
      date: now, content: .ready(SyntheticWidget.running.snapshot(now: now, practice: true)))
    CareWidgetEntry(
      date: now, content: .ready(WidgetSnapshot(summary: Summary(events: [feed]), generatedAt: now))
    )
    CareWidgetEntry(date: now, content: .emptyDemo)
    CareWidgetEntry(date: now, content: .empty)
    CareWidgetEntry(date: now, content: .unavailable)
  }
#endif
