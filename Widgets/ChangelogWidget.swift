import Core
import SwiftUI
import WidgetKit

@main
struct ChangelogWidgetBundle: WidgetBundle {
  var body: some Widget {
    ChangelogWidget()
    FeedTimerLiveActivity()
  }
}

struct ChangelogWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: CareWidgetFile.kind, provider: CareWidgetProvider()) { entry in
      CareWidgetView(entry: entry)
    }
    .configurationDisplayName("Care times")
    .description("See when the last feed started and when the last diaper was changed.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
  }
}

private struct CareWidgetView: View {
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var colorScheme

  let entry: CareWidgetEntry

  private var isHome: Bool { family != .accessoryRectangular }
  private var palette: PebblePalette { colorScheme == .dark ? .dark : .light }

  var body: some View {
    VStack(alignment: .leading, spacing: isHome ? 8 : 2) {
      if isHome {
        Text(isPractice ? "Changelog · Practice" : "Changelog")
          .font(.caption)
          .foregroundStyle(palette.textSecondary)
      } else if isPractice {
        Text("Practice")
      }
      switch entry.content {
      case .empty: Text("No entries yet.")
      case .unavailable: Text("Unavailable")
      case .ready where entry.isEmptyPractice: Text("No entries yet.")
      case .ready(let snapshot):
        if family == .systemMedium || family == .systemLarge {
          CareDetailsView(
            snapshot: snapshot, now: entry.date, large: family == .systemLarge, palette: palette)
        } else {
          VStack(alignment: .leading, spacing: isHome ? 8 : 2) {
            row(
              snapshot.runningFeedStart == nil ? "Last feed" : "Feed started",
              glyph: "glyph-nurse", date: snapshot.runningFeedStart ?? snapshot.lastFeedStart)
            row(isHome ? "Diaper" : "Last change", glyph: "glyph-diaper", date: snapshot.lastDiaper)
          }
        }
      }
    }
    .font(isHome ? .subheadline : .caption)
    .foregroundStyle(isHome ? palette.textPrimary : Color.primary)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .privacySensitive()
    .widgetURL(CareWidgetFile.todayURL)
    .containerBackground(isHome ? palette.surfaceRaised : Color.clear, for: .widget)
  }

  private var isPractice: Bool {
    if case .ready(let snapshot) = entry.content { return snapshot.practice == true }
    return false
  }

  @ViewBuilder
  private func row(_ label: LocalizedStringKey, glyph: String, date: Date?) -> some View {
    if isHome {
      HStack(spacing: 8) {
        Image(decorative: glyph)
          .resizable()
          .scaledToFit()
          .frame(width: 20, height: 20)
          .foregroundStyle(palette.chipGlyph)
        VStack(alignment: .leading, spacing: 0) {
          Text(label).font(.caption).foregroundStyle(palette.textSecondary)
          time(date)
        }
        .accessibilityElement(children: .combine)
      }
    } else {
      HStack(spacing: 4) {
        Text(label)
        Spacer(minLength: 0)
        time(date)
      }
      .accessibilityElement(children: .combine)
    }
  }

  @ViewBuilder private func time(_ date: Date?) -> some View {
    Group {
      if let date {
        if date <= entry.date {
          Text(MinuteText.ago(date, now: entry.date))
        } else {
          Text(date, format: .dateTime.hour().minute())
        }
      } else {
        Text("Not logged")
      }
    }
    .fontWeight(.semibold)
    .monospacedDigit()
    .privacySensitive()
  }
}
