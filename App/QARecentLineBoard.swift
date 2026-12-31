#if DEBUG && targetEnvironment(simulator)
  import Core
  import SwiftUI

  /// The six-hour line in the order of `docs/design/mockups/first-screen/cases-light.png`.
  struct QARecentLineBoard: View {
    let light: Bool

    private var palette: PebblePalette { light ? .light : .dark }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        sample("No recent entries", now: at(15), [])
        sample("One nursing session · Both sides", now: at(15), [nursing(at(11, 20), .both)])
        sample("Close together · Separate counts per lane", now: at(15), close)
        sample("12:15 AM · Across midnight", now: at(24, 15), midnight)
      }
      .foregroundStyle(palette.textPrimary)
      .background(palette.background)
      .environment(\.pebblePalette, palette)
      .environment(\.dynamicTypeSize, .large)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("recent-line-board")
    }

    private func sample(_ title: String, now: Date, _ entries: [TimelineEntry]) -> some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(title).font(.headline).padding(.horizontal, 16)
        RecentLineView(
          line: RecentLine(
            entries: entries.sorted { $0.value.date > $1.value.date }, running: nil, now: now),
          form: .full, scale: 1)
      }
      .padding(.vertical, 12)
    }

    private var close: [TimelineEntry] {
      [
        bottle(at(9, 18)), diaper(at(9, 58), .mixed),
        bottle(at(10, 50)), nursing(at(11), .left), bottle(at(11, 8)), nursing(at(11, 16), .right),
        diaper(at(11), .wet), diaper(at(11, 8), .dirty), diaper(at(11, 16), .wet),
        nursing(at(12, 45), .both), diaper(at(13, 8), .dirty),
        bottle(at(14, 5)), nursing(at(14, 15), .left), diaper(at(14, 42), .wet),
      ]
    }

    private var midnight: [TimelineEntry] {
      [
        nursing(at(20, 40), .left), diaper(at(21, 5), .wet), nursing(at(22, 30), .right),
        diaper(at(22, 50), .dirty), bottle(at(24, 5)),
      ]
    }

    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
      let day = DateComponents(year: 2026, month: 12, day: 15, hour: hour, minute: minute)
      return Calendar.current.date(from: day) ?? .distantPast
    }

    private func bottle(_ date: Date) -> TimelineEntry {
      TimelineEntry(id: UUID(), value: .bottle(date: date, amount: nil))
    }

    private func nursing(_ date: Date, _ side: Side) -> TimelineEntry {
      TimelineEntry(id: UUID(), value: .nursing(start: date, end: date + 600, side: side))
    }

    private func diaper(_ date: Date, _ kind: DiaperKind) -> TimelineEntry {
      TimelineEntry(id: UUID(), value: .diaper(date: date, kind: kind))
    }
  }
#endif
