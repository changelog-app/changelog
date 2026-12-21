import SwiftUI
import WidgetKit

struct LastFeedWidget: Widget {
  static let kind = CareWidgetFile.lastFeedKind

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: Self.kind, provider: CareWidgetProvider()) { entry in
      CareLockWidgetView(kind: .feed, entry: entry)
    }
    .pushHandler(CarePushHandler.self)
    .configurationDisplayName("Last feed")
    .description("See how long since the last feed.")
    .supportedFamilies([.accessoryCircular, .accessoryInline])
  }
}

struct LastDiaperWidget: Widget {
  static let kind = CareWidgetFile.lastDiaperKind

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: Self.kind, provider: CareWidgetProvider()) { entry in
      CareLockWidgetView(kind: .diaper, entry: entry)
    }
    .pushHandler(CarePushHandler.self)
    .configurationDisplayName("Last diaper")
    .description("See how long since the last diaper.")
    .supportedFamilies([.accessoryCircular, .accessoryInline])
  }
}

struct NextFeedWidget: Widget {
  static let kind = CareWidgetFile.nextFeedKind

  var body: some WidgetConfiguration {
    let provider = CareWidgetProvider(previewEstimate: true)
    return StaticConfiguration(kind: Self.kind, provider: provider) { entry in
      NextFeedWidgetView(entry: entry)
    }
    .pushHandler(CarePushHandler.self)
    .configurationDisplayName("Next feed estimate")
    .description("See the next feed estimate.")
    .supportedFamilies([.accessoryCircular, .accessoryInline])
  }
}

private struct NextFeedWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: CareWidgetEntry

  var body: some View {
    NextFeedAccessoryFace(content: entry.content, now: entry.date, family: family)
      .widgetURL(CareWidgetFile.todayURL)
      .containerBackground(.clear, for: .widget)
  }
}

private struct CareLockWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let kind: CareAccessoryFace.Kind
  let entry: CareWidgetEntry

  var body: some View {
    CareAccessoryFace(kind: kind, content: entry.content, now: entry.date, family: family)
      .widgetURL(CareWidgetFile.todayURL)
      .containerBackground(.clear, for: .widget)
  }
}
