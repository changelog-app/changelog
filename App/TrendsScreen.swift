import Core
import SwiftUI

struct TrendsScreen: View {
  let store: QuickLogStore
  let now: Date
  @State private var navigation = TrendsNavigation()
  @State private var cache = TrendsCache()
  @State private var adding = false
  @State private var choosingDate = false
  @State private var selection: EntryEditSession?
  @State private var edits = EntryEditHost()
  var preferences = SettingsPreferences()
  @Environment(\.calendar) private var calendar
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    content
      .navigationTitle("Trends")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Add measurement", systemImage: "plus") { adding = true }
            .disabled(store.phase != .ready)
            .accessibilityIdentifier("addMeasurement")
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) { JournalFeedback(store: store) }
      .sheet(isPresented: $adding) {
        GrowthEntrySheet(store: store)
      }
      .sheet(item: $selection) {
        edits.dismissed(showing: selection)
      } content: { session in
        EntryEditSheet(session: session)
      }
      .onChange(of: selection?.id) { edits.shows(selection) }
      .sheet(isPresented: $choosingDate) {
        TrendsDatePicker(
          date: navigation.selectedDay(now: now, calendar: calendar)
            ?? navigation.period(now: now, calendar: calendar).start, latest: now
        ) { navigation.select($0, now: now, calendar: calendar) }
        .presentationBackground(palette.background)
      }
  }

  private var content: some View {
    ScrollView {
      FailedEntryBanners(store: store)
        .padding(.horizontal, Pebble.Spacing.screenMargin)
      if store.summary != nil {
        LazyVStack(alignment: .leading, spacing: 0) {
          TrendsControls(navigation: $navigation, now: now, text: text) { choosingDate = true }
          sections
        }
        .padding(.bottom, Pebble.Spacing.sectionGapTimeline)
      } else if store.phase != .unavailable {
        ProgressView("Opening journal")
      }
    }
    .foregroundStyle(palette.textPrimary)
  }

  private var text: TrendsText {
    TrendsText(
      calendar: calendar, volumeUnit: preferences.volumeUnit, growthUnits: preferences.growthUnits)
  }

  @ViewBuilder private var sections: some View {
    let trends = cache.trends(store.entries, calendar: calendar)
    let period = navigation.period(now: now, calendar: calendar)
    let day = navigation.selectedDay(now: now, calendar: calendar)
    let category = navigation.category
    TrendsSummary(
      navigation: $navigation, trends: trends, period: period, day: day, now: now, text: text)
    if day != nil || trends.values(in: period).entryCount(category) > 0 {
      TrendsListHeader(
        title: day.map(text.day) ?? text.range(period, now: now),
        value: text.summary(
          category, values: day.map(trends.values(on:)) ?? trends.values(in: period),
          beforeFirstEntry: day.map(trends.isBeforeLog) ?? false),
        showAll: day == nil ? nil : { navigation.select(nil, now: now, calendar: calendar) })
      TrendsEntryList(
        trends: trends, category: category, days: day.map { [$0] } ?? period.days,
        showsDays: day == nil && category != .growth, text: text,
        enabled: store.phase == .ready,
        edit: { selection = EntryEditSession(store: store, entry: $0) })
    }
  }
}

/// Groups the log again only when it or the calendar changes, not on each minute.
@MainActor
private final class TrendsCache {
  private var entries: [TimelineEntry] = []
  private var calendar: Calendar?
  private var trends: Trends?

  func trends(_ entries: [TimelineEntry], calendar: Calendar) -> Trends {
    if let trends, self.calendar == calendar, self.entries == entries { return trends }
    let trends = Trends(entries: entries, calendar: calendar)
    self.entries = entries
    self.calendar = calendar
    self.trends = trends
    return trends
  }
}

/// The day or period above its value, and the way back to all days.
private struct TrendsListHeader: View {
  let title: String
  let value: String
  let showAll: (() -> Void)?
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout())
    layout {
      VStack(alignment: .leading, spacing: 0) {
        Text(title).font(Pebble.TypeStyle.trendsLabel.weight(.bold))
        Text(value).font(Pebble.TypeStyle.pillLabel).foregroundStyle(palette.textSecondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isHeader)
      .accessibilityIdentifier("trendsListHeader")
      if let showAll {
        Button("All days", action: showAll)
          .buttonStyle(TrendsLinkStyle())
          .accessibilityIdentifier("trendsAllDays")
      }
    }
    .padding(.horizontal, Pebble.Spacing.readingInset)
    .padding(.vertical, 4)
    .frame(minHeight: Pebble.Size.Trends.footerHeight)
    .background(palette.surfaceRecessed)
  }
}

struct TrendsLinkStyle: ButtonStyle {
  @Environment(\.pebblePalette) private var palette

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(Pebble.TypeStyle.trendsLabel.weight(.semibold))
      .foregroundStyle(palette.logButtonGlyph)
      .frame(minHeight: Pebble.Size.minTapTarget)
      .contentShape(Rectangle())
      .opacity(configuration.isPressed ? 0.6 : 1)
  }
}

private struct TrendsDatePicker: View {
  @State var date: Date
  let latest: Date
  let choose: (Date) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        DatePicker("Date", selection: $date, in: ...latest, displayedComponents: .date)
          .datePickerStyle(.graphical)
          .padding(.horizontal, Pebble.Spacing.screenMargin)
      }
      .navigationTitle("Choose a day")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Show") {
            choose(date)
            dismiss()
          }
        }
      }
    }
    .presentationDetents([.medium, .large])
  }
}
