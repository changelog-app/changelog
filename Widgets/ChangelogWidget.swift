import Core
import SwiftUI
import WidgetKit

@main
struct ChangelogWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: CareWidgetFile.kind, provider: CareWidgetProvider()) { entry in
      CareWidgetView(entry: entry)
    }
    .configurationDisplayName("Care times")
    .description("See when the last feed started and when the last diaper was changed.")
    .supportedFamilies([.systemSmall, .accessoryRectangular])
  }
}

private struct CareWidgetView: View {
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var colorScheme

  let entry: CareWidgetEntry

  private var isHome: Bool { family == .systemSmall }
  private var palette: PebblePalette { colorScheme == .dark ? .dark : .light }

  var body: some View {
    VStack(alignment: .leading, spacing: isHome ? 8 : 2) {
      if isHome {
        Text("Changelog")
          .font(.caption)
          .foregroundStyle(palette.textSecondary)
      }
      switch entry.content {
      case .empty: Text("No entries yet.")
      case .unavailable: Text("Unavailable")
      case .ready(let snapshot):
        row(
          snapshot.runningFeedStart == nil ? "Last feed" : "Feed started",
          glyph: "glyph-nurse", date: snapshot.runningFeedStart ?? snapshot.lastFeedStart)
        row(isHome ? "Diaper" : "Last change", glyph: "glyph-diaper", date: snapshot.lastDiaper)
      }
    }
    .font(isHome ? .subheadline : .caption)
    .foregroundStyle(isHome ? palette.textPrimary : Color.primary)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
    .containerBackground(isHome ? palette.surfaceRaised : Color.clear, for: .widget)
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
      }
    } else {
      HStack(spacing: 4) {
        Text(label)
        Spacer(minLength: 0)
        time(date)
      }
      .privacySensitive()
    }
  }

  @ViewBuilder private func time(_ date: Date?) -> some View {
    Group {
      if let date {
        if date <= entry.date {
          Text("\(date, style: .relative) ago")
        } else {
          Text(date, style: .time)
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
