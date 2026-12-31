import Core
import SwiftUI

struct TimelineDayHeader: View {
  let day: TimelineDay
  let store: QuickLogStore
  let running: CareEvent?
  let estimate: (Date) -> NextFeedEstimate
  let selectedID: UUID?
  /// False for the newest day while the first screen shows the last six hours.
  let showsLine: Bool
  let focused: AccessibilityFocusState<Date?>.Binding
  /// The day "Show entries" asks VoiceOver to go to.
  @Binding var focusRequest: Date?
  let onMark: (DayLineModel.Mark) -> Void
  let goToLatest: (UUID) -> Void

  @Environment(\.calendar) private var calendar
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    let runningIDs = Set([running?.id].compactMap(\.self))
    let start = day.window.lowerBound
    let title = start.formatted(
      Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        .weekday(.wide).day().month(.wide))
    let counts = day.summary(runningIDs: runningIDs)
    let since = start.formatted(
      Date.FormatStyle(time: .shortened, timeZone: calendar.timeZone))
    let summary = day.isTonight ? String(localized: "Since \(since): \(counts)") : counts
    VStack(alignment: .leading, spacing: Pebble.TimelineDayHeader.titleToSummary) {
      (day.isTonight ? Text("Tonight") : Text(title))
        .font(Pebble.TypeStyle.cardTitle)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("timelineDay")
        .accessibilityFocused(focused, equals: day.id)
        .task(id: focusRequest == day.id) {
          guard focusRequest == day.id else { return }
          await Task.yield()
          guard !Task.isCancelled else { return }
          focused.wrappedValue = day.id
          focusRequest = nil
        }
        .accessibilityActions {
          if let newest = day.rows.max(by: { $0.value.date < $1.value.date }) {
            Button("Go to latest entry") { goToLatest(newest.id) }
          }
        }
      Text(summary)
        .font(Pebble.TypeStyle.meta)
        .foregroundStyle(palette.textSecondary)
        // The line speaks it.
        .accessibilityHidden(showsLine)
      if showsLine {
        let line = { (now: Date) in
          DayLine(
            day: day, now: now, runningIDs: runningIDs, runningStart: running?.date,
            estimate: day.isCurrent ? estimate(now) : .off, selectedID: selectedID, title: title,
            summary: summary, onMark: onMark)
        }
        Group {
          if day.isCurrent { EachMinute(store: store, content: line) } else { line(start) }
        }
        .padding(
          .top, Pebble.TimelineDayHeader.summaryToLine - Pebble.TimelineDayHeader.titleToSummary)
      }
    }
    .padding(.top, Pebble.TimelineDayHeader.top)
    .padding(.horizontal, Pebble.TimelineDayHeader.sides)
    .padding(.bottom, Pebble.TimelineDayHeader.bottom)
    .privacySensitive()
  }
}
