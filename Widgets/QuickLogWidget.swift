import SwiftUI
import WidgetKit

struct QuickLogWidget: Widget {
  static let kind = CareWidgetFile.quickLogKind

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: Self.kind, provider: CareWidgetProvider()) { entry in
      QuickLogWidgetView(entry: entry)
    }
    .configurationDisplayName("Quick log")
    .description("Log a diaper or start and stop timers.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}

private struct QuickLogWidgetView: View {
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var colorScheme
  let entry: CareWidgetEntry

  var body: some View {
    let palette: PebblePalette = colorScheme == .dark ? .dark : .light
    QuickLogFace(content: entry.content, now: entry.date, family: family, palette: palette)
      .containerBackground(palette.surfaceRaised, for: .widget)
  }
}
