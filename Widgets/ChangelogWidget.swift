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
    .pushHandler(CarePushHandler.self)
    .configurationDisplayName("Care times")
    .description("See when the last feed started and when the last diaper was changed.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
  }
}

private struct CarePushHandler: WidgetPushHandler {
  func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
    try? WidgetCredentials.stage(
      token: widgets.contains { $0.kind == CareWidgetFile.kind } ? pushInfo.token : nil)
  }
}

private struct CareWidgetView: View {
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var colorScheme
  let entry: CareWidgetEntry

  private var palette: PebblePalette { colorScheme == .dark ? .dark : .light }

  var body: some View {
    content
      .privacySensitive()
      .widgetURL(CareWidgetFile.todayURL)
      .containerBackground(
        family == .accessoryRectangular ? Color.clear : palette.surfaceRaised, for: .widget)
  }

  @ViewBuilder private var content: some View {
    switch entry.content {
    case .ready(let snapshot):
      CareWidgetFace(snapshot: snapshot, now: entry.date, family: family, palette: palette)
    case .empty, .emptyDemo, .unavailable, .practiceUnavailable:
      VStack(alignment: .leading) {
        CareWidgetHeader(content: entry.content, family: family, palette: palette)
        switch entry.content {
        case .empty, .emptyDemo: Text("No entries yet.")
        default: Text("Unavailable")
        }
      }
      .accessibilityElement(children: .combine)
    }
  }
}
