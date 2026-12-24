import SwiftUI
import WidgetKit

struct NextFeedWidget: Widget {
  static let kind = CareWidgetFile.nextFeedKind

  var body: some WidgetConfiguration {
    let provider = CareWidgetProvider(previewEstimate: true)
    return StaticConfiguration(kind: Self.kind, provider: provider) { entry in
      NextFeedAccessoryFace(content: entry.content, now: entry.date)
        .widgetURL(CareWidgetFile.todayURL)
        .containerBackground(.clear, for: .widget)
    }
    .pushHandler(CarePushHandler.self)
    .configurationDisplayName(NextFeedAccessoryFace.title)
    .description(NextFeedAccessoryFace.galleryDescription)
    .supportedFamilies([.accessoryRectangular])
  }
}
