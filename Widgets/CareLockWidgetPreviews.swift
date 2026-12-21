#if DEBUG
  import Core
  import SwiftUI
  import WidgetKit

  private func lockPreview(_ state: SyntheticWidget) -> CareWidgetEntry {
    let now = Calendar.current.date(bySettingHour: 14, minute: 41, second: 0, of: .now) ?? .now
    return CareWidgetEntry(date: now, content: .ready(state.snapshot(now: now)))
  }

  private func longLockPreview() -> CareWidgetEntry {
    let now = Date.now
    let date = now.addingTimeInterval(-1565 * 60)
    let summary = Summary(events: [
      CareEvent(date: date, kind: .diaper(.wet)),
      CareEvent(date: date, kind: .bottle(amount: Volume(value: 90, unit: .milliliters))),
    ])
    return CareWidgetEntry(
      date: now, content: .ready(WidgetSnapshot(summary: summary, generatedAt: now)))
  }

  #Preview(as: .accessoryCircular) {
    LastFeedWidget()
  } timeline: {
    lockPreview(.idle)
    lockPreview(.running)
    longLockPreview()
    CareWidgetEntry(date: .now, content: .emptyDemo)
    CareWidgetEntry(date: .now, content: .empty)
    CareWidgetEntry(date: .now, content: .unavailable)
  }

  #Preview(as: .accessoryInline) {
    LastFeedWidget()
  } timeline: {
    lockPreview(.idle)
    lockPreview(.running)
    CareWidgetEntry(date: .now, content: .emptyDemo)
    CareWidgetEntry(date: .now, content: .empty)
    CareWidgetEntry(date: .now, content: .unavailable)
  }

  #Preview(as: .accessoryCircular) {
    LastDiaperWidget()
  } timeline: {
    lockPreview(.idle)
    longLockPreview()
    CareWidgetEntry(date: .now, content: .emptyDemo)
    CareWidgetEntry(date: .now, content: .empty)
    CareWidgetEntry(date: .now, content: .unavailable)
  }

  #Preview(as: .accessoryInline) {
    LastDiaperWidget()
  } timeline: {
    lockPreview(.idle)
    CareWidgetEntry(date: .now, content: .emptyDemo)
    CareWidgetEntry(date: .now, content: .empty)
    CareWidgetEntry(date: .now, content: .unavailable)
  }
#endif
