import AppIntents
import Core
import SwiftUI
import WidgetKit

enum QuickLogSlot: String, AppEnum {
  case empty, off, bottle, wet, dirty, nursing, pump

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Quick log button"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .empty: "Empty", .off: "Off", .bottle: "Bottle", .wet: "Wet",
    .dirty: "Dirty", .nursing: "Nursing", .pump: "Pump",
  ]
}

struct QuickLogConfiguration: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Quick log buttons"
  static let description = IntentDescription("Choose which buttons appear on this widget.")

  // Older small widgets stored the numbered fields. Only an unset position inherits one.
  @Parameter(title: "Top left") var topLeft: QuickLogSlot?
  @Parameter(title: "Top right") var topRight: QuickLogSlot?
  @Parameter(title: "Bottom left") var bottomLeft: QuickLogSlot?
  @Parameter(title: "Bottom right") var bottomRight: QuickLogSlot?

  @Parameter(title: "Button 1", default: .empty) var first: QuickLogSlot
  @Parameter(title: "Button 2", default: .empty) var second: QuickLogSlot
  @Parameter(title: "Button 3", default: .empty) var third: QuickLogSlot
  @Parameter(title: "Button 4", default: .empty) var fourth: QuickLogSlot
  @Parameter(title: "Button 5", default: .empty) var fifth: QuickLogSlot

  static var parameterSummary: some ParameterSummary {
    When(widgetFamily: .equalTo, .systemSmall) {
      Summary(
        """
        Empty slots follow Settings. Choose Off to show fewer buttons. \
        On the small widget, a running timer can replace the last button so you can stop it.
        """
      ) {
        \.$topLeft
        \.$topRight
        \.$bottomLeft
        \.$bottomRight
      }
    } otherwise: {
      Summary("Empty slots follow Settings. Choose Off to show fewer buttons.") {
        \.$first
        \.$second
        \.$third
        \.$fourth
        \.$fifth
      }
    }
  }

  func slots(for family: WidgetFamily) -> [QuickLogWidgetLayout.Slot] {
    let choices =
      family == .systemSmall
      ? [topLeft ?? first, topRight ?? second, bottomLeft ?? third, bottomRight ?? fourth]
      : [first, second, third, fourth, fifth]
    return choices.compactMap {
      QuickLogWidgetLayout.Slot(rawValue: $0.rawValue)
    }
  }
}

struct QuickLogWidgetEntry: WidgetKit.TimelineEntry {
  let care: CareWidgetEntry
  let slots: [QuickLogWidgetLayout.Slot]
  var confirmation: QuickLogConfirmation?

  var date: Date { care.date }
}

private struct QuickLogWidgetProvider: AppIntentTimelineProvider {
  typealias Entry = QuickLogWidgetEntry
  private let care = CareWidgetProvider()

  func placeholder(in context: Context) -> Entry {
    QuickLogWidgetEntry(care: care.entry(isPreview: true), slots: [])
  }

  func snapshot(for intent: QuickLogConfiguration, in context: Context) async -> Entry {
    let entry = await care.refreshedEntry(isPreview: context.isPreview)
    return QuickLogWidgetEntry(care: entry, slots: intent.slots(for: context.family))
  }

  func timeline(
    for intent: QuickLogConfiguration, in context: Context
  ) async -> WidgetKit.Timeline<Entry> {
    let entry = await care.refreshedEntry(isPreview: context.isPreview)
    let timeline = entry.timeline
    let slots = intent.slots(for: context.family)
    let confirmation = context.isPreview ? nil : CareWidgetFile.confirmation()
    return WidgetKit.Timeline(
      entries: timeline.entries.map { minute in
        QuickLogWidgetEntry(
          care: minute, slots: slots,
          confirmation: confirmation.flatMap { minute.date < $0.expiry ? $0 : nil })
      },
      policy: confirmation.map { .after($0.expiry) } ?? timeline.policy)
  }
}

struct QuickLogWidget: Widget {
  static let kind = CareWidgetFile.quickLogKind

  var body: some WidgetConfiguration {
    AppIntentConfiguration(
      kind: Self.kind, intent: QuickLogConfiguration.self, provider: QuickLogWidgetProvider()
    ) { entry in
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
  let entry: QuickLogWidgetEntry

  var body: some View {
    let palette: PebblePalette = colorScheme == .dark ? .dark : .light
    QuickLogFace(
      content: entry.care.content, now: entry.date, family: family, palette: palette,
      slots: entry.slots, confirmation: entry.confirmation
    )
    .containerBackground(palette.surfaceRaised, for: .widget)
  }
}
