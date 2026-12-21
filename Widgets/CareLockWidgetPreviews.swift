#if DEBUG
  import Core
  import SwiftUI
  import WidgetKit

  private func lockPreview(_ state: SyntheticWidget, practice: Bool = false) -> CareWidgetEntry {
    let now = Calendar.current.date(bySettingHour: 14, minute: 41, second: 0, of: .now) ?? .now
    return CareWidgetEntry(date: now, content: .ready(state.snapshot(now: now, practice: practice)))
  }

  #Preview(as: .accessoryCircular) {
    LastFeedWidget()
  } timeline: {
    lockPreview(.idle)
    lockPreview(.running)
    lockPreview(.long)
    CareWidgetEntry(date: .now, content: .emptyDemo)
    CareWidgetEntry(date: .now, content: .empty)
    CareWidgetEntry(date: .now, content: .unavailable)
  }

  #Preview(as: .accessoryInline) {
    LastFeedWidget()
  } timeline: {
    lockPreview(.idle)
    lockPreview(.running)
    lockPreview(.long)
    CareWidgetEntry(date: .now, content: .emptyDemo)
    CareWidgetEntry(date: .now, content: .empty)
    CareWidgetEntry(date: .now, content: .unavailable)
  }

  #Preview(as: .accessoryCircular) {
    LastDiaperWidget()
  } timeline: {
    lockPreview(.idle)
    lockPreview(.long)
    CareWidgetEntry(date: .now, content: .emptyDemo)
    CareWidgetEntry(date: .now, content: .empty)
    CareWidgetEntry(date: .now, content: .unavailable)
  }

  #Preview(as: .accessoryInline) {
    LastDiaperWidget()
  } timeline: {
    lockPreview(.idle)
    lockPreview(.long)
    CareWidgetEntry(date: .now, content: .emptyDemo)
    CareWidgetEntry(date: .now, content: .empty)
    CareWidgetEntry(date: .now, content: .unavailable)
  }

  #Preview(as: .accessoryCircular) {
    NextFeedWidget()
  } timeline: {
    lockPreview(.idle)
    lockPreview(.lateEstimate)
    lockPreview(.running)
    lockPreview(.running, practice: true)
    CareWidgetEntry(date: .now, content: .empty)
    CareWidgetEntry(date: .now, content: .unavailable)
  }

  #Preview(as: .accessoryInline) {
    NextFeedWidget()
  } timeline: {
    lockPreview(.idle)
    lockPreview(.lateEstimate)
    lockPreview(.running)
    lockPreview(.running, practice: true)
    CareWidgetEntry(date: .now, content: .empty)
    CareWidgetEntry(date: .now, content: .unavailable)
  }
#endif
