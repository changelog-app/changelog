import AppIntents
import Core
import SwiftUI
import WidgetKit

enum QuickLogSlot: String, AppEnum {
  case empty, off, bottle, wet, dirty, mixed, nursing, pump

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Quick log button"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .empty: "Empty", .off: "Off", .bottle: "Bottle", .wet: "Wet",
    .dirty: "Dirty", .mixed: "Mixed", .nursing: "Nursing", .pump: "Pump",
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
      Summary("Choose which buttons appear.") {
        \.$topLeft
        \.$topRight
        \.$bottomLeft
        \.$bottomRight
      }
    } otherwise: {
      Summary("Choose which buttons appear.") {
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

struct QuickLogWidgetEntry: WidgetKit.TimelineEntry, Equatable {
  let care: CareWidgetEntry
  let slots: [QuickLogWidgetLayout.Slot]
  var confirmation: QuickLogConfirmation?

  var date: Date { care.date }

  /// Without a readable real snapshot there is no save to confirm. The reload at expiry still removes the file.
  static func timeline(
    _ care: WidgetKit.Timeline<CareWidgetEntry>, slots: [QuickLogWidgetLayout.Slot],
    confirmation: QuickLogConfirmation?
  ) -> WidgetKit.Timeline<Self> {
    let ready = care.entries.first.map { $0.content.snapshot != nil && !$0.content.practice }
    let shown = ready == true ? confirmation : nil
    return WidgetKit.Timeline(
      entries: care.entries.map { minute in
        Self(
          care: minute, slots: slots,
          confirmation: shown.flatMap { minute.date < $0.expiry ? $0 : nil })
      },
      policy: confirmation.map { .after($0.expiry) } ?? care.policy)
  }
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
    return QuickLogWidgetEntry.timeline(
      entry.timeline, slots: intent.slots(for: context.family),
      confirmation: context.isPreview ? nil : CareWidgetFile.confirmation())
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
    // iOS shows this in the gallery and in Edit Widget, but never the parameter summary.
    .description(
      """
      Log a bottle or diaper in one tap, start and stop nursing, or open the pump sheet. \
      Empty slots follow Settings. Choose Off to show fewer buttons. \
      On the small widget, a running nursing timer can replace the last button so you can stop it.
      """
    )
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}

private struct QuickLogWidgetView: View {
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.showsWidgetContainerBackground) private var showsBackground
  @Environment(\.widgetContentMargins) private var margins
  @Environment(\.widgetRenderingMode) private var mode
  let entry: QuickLogWidgetEntry

  var body: some View {
    let palette = PebblePalette.widget(
      colorScheme, family: family, mode: mode, showsBackground: showsBackground)
    QuickLogFace(
      content: entry.care.content, now: entry.date, family: family, palette: palette,
      slots: entry.slots, confirmation: entry.confirmation
    )
    .widgetFace(palette, margins: margins)
    .widgetSurface(palette.surfaceRaised, entry: entry)
  }
}
