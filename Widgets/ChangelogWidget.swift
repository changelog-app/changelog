import Core
import SwiftUI
import WidgetKit

@main
struct ChangelogWidgets: WidgetBundle {
  var body: some Widget {
    ChangelogWidget()
    NextFeedWidget()
    QuickLogWidget()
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
    .description("See the last 12 hours of feeds and diapers.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
  }
}

private struct CareWidgetView: View {
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.showsWidgetContainerBackground) private var showsBackground
  @Environment(\.widgetContentMargins) private var margins
  @Environment(\.widgetRenderingMode) private var mode
  let entry: CareWidgetEntry

  private var palette: PebblePalette {
    .widget(colorScheme, family: family, mode: mode, showsBackground: showsBackground)
  }

  var body: some View {
    CareWidgetFace(
      content: entry.content, now: entry.date, family: family, palette: palette,
      standby: !showsBackground, margins: margins
    )
    .widgetURL(CareWidgetFile.todayURL)
    .widgetFace(palette, margins: margins)
    .containerBackground(
      family == .accessoryRectangular ? Color.clear : palette.surfaceRaised, for: .widget)
  }
}

#if DEBUG
  private func previewEntry(_ state: SyntheticWidget, practice: Bool = false) -> CareWidgetEntry {
    let now = Calendar.current.date(bySettingHour: 14, minute: 41, second: 0, of: .now) ?? .now
    return CareWidgetEntry(date: now, content: .ready(state.snapshot(now: now, practice: practice)))
  }

  #Preview(as: .systemSmall) {
    ChangelogWidget()
  } timeline: {
    previewEntry(.idle)
    previewEntry(.running)
    previewEntry(.dense)
  }

  #Preview(as: .systemMedium) {
    ChangelogWidget()
  } timeline: {
    previewEntry(.idle)
    previewEntry(.running)
    previewEntry(.dense)
  }

  #Preview(as: .systemLarge) {
    ChangelogWidget()
  } timeline: {
    previewEntry(.idle)
    previewEntry(.running)
    previewEntry(.dense)
  }

  #Preview(as: .accessoryRectangular) {
    ChangelogWidget()
  } timeline: {
    previewEntry(.idle)
    previewEntry(.running)
    CareWidgetEntry(date: .now, content: .empty)
    previewEntry(.idle, practice: true)
  }

  #Preview("Quick log", as: .systemSmall) {
    QuickLogWidget()
  } timeline: {
    QuickLogWidgetEntry(care: previewEntry(.idle), slots: [])
    QuickLogWidgetEntry(care: previewEntry(.running), slots: [])
    QuickLogWidgetEntry(care: previewEntry(.both), slots: [])
  }

  #Preview("Quick log", as: .systemMedium) {
    QuickLogWidget()
  } timeline: {
    QuickLogWidgetEntry(care: previewEntry(.idle), slots: [])
    QuickLogWidgetEntry(care: previewEntry(.running), slots: [])
    QuickLogWidgetEntry(care: previewEntry(.both), slots: [])
    QuickLogWidgetEntry(care: previewEntry(.dense), slots: [])
  }
#endif
