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
          date: navigation.selectedDay(now: now, calendar: calendar, since: growth.since)
            ?? navigation.period(now: now, calendar: calendar, since: growth.since).start,
          earliest: navigation.earliestDay(now: now, calendar: calendar, since: growth.since),
          latest: now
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
          TrendsControls(
            navigation: $navigation, since: growth.since, now: now, text: text
          ) { choosingDate = true }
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
      calendar: calendar, volumeUnit: preferences.volumeUnit, growthUnits: preferences.growthUnits,
      percentiles: growth.percentiles)
  }

  private var growth: TrendsCache.Log {
    cache.log(store.entries, details: store.birth.values, calendar: calendar)
  }

  @ViewBuilder private var sections: some View {
    let trends = growth.trends
    let period = navigation.period(now: now, calendar: calendar, since: growth.since)
    let day = navigation.selectedDay(now: now, calendar: calendar, since: growth.since)
    let category = navigation.category
    let days = (day.map { [$0] } ?? period.days).filter {
      !trends.entries(category, on: $0).isEmpty
    }
    TrendsSummary(
      navigation: $navigation, trends: trends, period: period, since: growth.since, day: day,
      now: now, text: text)
    if day != nil || trends.values(in: period).entryCount(category) > 0 {
      TrendsListHeader(
        title: day.map(text.day)
          ?? (period.span == .allTime ? "All time" : text.range(period, now: now)),
        value: dayValue(day, in: trends)
          ?? text.summary(
            category, values: day.map(trends.values(on:)) ?? trends.values(in: period),
            beforeFirstEntry: day.map(trends.isBeforeLog) ?? false),
        sideBySide: category == .growth && day == nil,
        showAll: day == nil ? nil : { navigation.select(nil, now: now, calendar: calendar) })
      TrendsEntryList(
        trends: trends, category: category, days: days,
        showsDays: day == nil && category != .growth, text: text,
        enabled: store.phase == .ready,
        edit: { selection = EntryEditSession(store: store, entry: $0) })
      let measurements = category == .growth ? days.flatMap { trends.entries(.growth, on: $0) } : []
      if text.hasPercentiles(measurements) {
        Text(PercentileText.ageNote)
          .font(Pebble.TypeStyle.meta)
          .foregroundStyle(palette.textSecondary)
          .padding(.horizontal, Pebble.Spacing.readingInset)
          .padding(.top, 12)
          .accessibilityIdentifier("trendsAgeNote")
      }
    }
  }

  private func dayValue(_ day: Date?, in trends: Trends) -> String? {
    guard let day, navigation.category == .growth else { return nil }
    let field = navigation.growthField
    return text.dayValue(field, readings: trends.readings(field, on: day))
  }
}

/// Groups the log again only when it, the birth details or the calendar change, not on each minute.
@MainActor
private final class TrendsCache {
  struct Log {
    let trends: Trends
    let percentiles: GrowthPercentiles?
    /// Where All time starts: at birth or at the first measurement, whichever is earlier.
    let since: Date?
  }

  private var entries: [TimelineEntry] = []
  private var details = BirthDetailValues()
  private var calendar: Calendar?
  private var log: Log?

  func log(
    _ entries: [TimelineEntry], details: BirthDetailValues, calendar: Calendar
  ) -> Log {
    if let log, self.calendar == calendar, self.details == details, self.entries == entries {
      return log
    }
    let trends = Trends(entries: entries, calendar: calendar)
    let complete = details.birthDate != nil && details.sex != nil
    let log = Log(
      trends: trends,
      percentiles: (complete ? PercentileText.table : nil).flatMap {
        GrowthPercentiles(table: $0, details: details, entries: entries, calendar: calendar)
      },
      since: [details.birthDate?.start(in: calendar), trends.firstMeasurement]
        .compactMap(\.self).min())
    self.entries = entries
    self.details = details
    self.calendar = calendar
    self.log = log
    return log
  }
}

/// The day or period above its value, and the way back to all days.
private struct TrendsListHeader: View {
  let title: String
  let value: String
  var sideBySide = false
  let showAll: (() -> Void)?
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let stacked = typeSize.isAccessibilitySize
    let layout =
      stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout())
    let words =
      sideBySide && !stacked
      ? AnyLayout(HStackLayout(alignment: .firstTextBaseline))
      : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
    layout {
      words {
        Text(title).font(Pebble.TypeStyle.trendsLabel.weight(.bold))
        if sideBySide, !stacked { Spacer() }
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
  let earliest: Date?
  let latest: Date
  let choose: (Date) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        DatePicker(
          "Date", selection: $date, in: (earliest ?? .distantPast)...latest,
          displayedComponents: .date
        )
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
