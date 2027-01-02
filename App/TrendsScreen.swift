import Core
import SwiftUI

struct TrendsScreen: View {
  let store: QuickLogStore
  let now: Date
  let routing: MainScreenRouting
  @State private var navigation = TrendsNavigation()
  @State private var cache = TrendsCache()
  @State private var adding: LogDrawerDraft?
  @State private var choosingDate = false
  @State private var selection: EntryEditSession?
  @State private var edits = EntryEditHost()
  @State private var room = CGSize.zero
  @State private var birthDetail: BirthDetailField?
  @AppStorage(PercentileHint.hiddenKey) private var hintHidden = false
  @AccessibilityFocusState private var focus: TrendsFocus?
  var preferences = SettingsPreferences()
  @Environment(\.calendar) private var calendar
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    content
      .navigationTitle("Trends")
      .navigationBarTitleDisplayMode(.inline)
      .toolbarVisibility(.hidden, for: .navigationBar)
      .fadesUnderStatusBar()
      .onChange(of: routing.addRequests[.trends]) {
        adding = .opening(.growth, over: adding, in: store)
      }
      .onGeometryChange(for: CGSize.self) {
        $0.size
      } action: {
        room = $0
      }
      // On the screen: the hint can go while its drawer is open.
      .modifier(BirthDetailDrawer(store: store, field: $birthDetail))
      .sheet(item: $adding) {
        GrowthEntrySheet(store: store, draft: $0)
      }
      .sheet(item: $selection) {
        edits.dismissed(showing: selection)
      } content: { session in
        EntryEditSheet(session: session)
      }
      .onChange(of: selection?.id) { edits.shows(selection) }
      // Each visit: the page stays while another one shows.
      .onAppear { usesGrowth() }
      .onChange(of: navigation.category) { usesGrowth() }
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
      if store.summary != nil {
        LazyVStack(alignment: .leading, spacing: 0) {
          TrendsControls(
            navigation: $navigation, since: growth.since, now: now, text: text, focus: $focus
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

  private func usesGrowth() {
    if navigation.category == .growth { AppReports.shared.use(.growth) }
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
    let days = Report.timed(.calculateTrends) {
      let days = (day.map { [$0] } ?? period.days).filter {
        !trends.entries(category, on: $0).isEmpty
      }
      Report.size(.days, days.count)
      return days
    }
    if category == .growth {
      growthSummary(trends, period: period, day: day)
    } else {
      TrendsSummary(
        navigation: $navigation, trends: trends, period: period, since: growth.since, day: day,
        now: now, text: text)
    }
    if category == .growth {
      if let day, trends.firstMeasurement != nil {
        TrendsListHeader(
          title: days.isEmpty ? text.day(day) : text.weekdayName(day),
          value: days.isEmpty ? "No measurements" : nil,
          showAll: { navigation.select(nil, now: now, calendar: calendar) })
      }
    } else if day != nil || trends.values(in: period).entryCount(category) > 0 {
      TrendsListHeader(
        title: day.map(text.day) ?? text.range(period, now: now),
        value: text.summary(
          category, values: day.map(trends.values(on:)) ?? trends.values(in: period),
          beforeFirstEntry: day.map(trends.isBeforeLog) ?? false),
        showAll: day == nil ? nil : { navigation.select(nil, now: now, calendar: calendar) })
    }
    TrendsEntryList(
      trends: trends, category: category, days: days,
      showsDays: day == nil && category != .growth, text: text,
      enabled: store.phase == .ready,
      edit: { selection = EntryEditSession(store: store, entry: $0) })
  }

  private func growthSummary(
    _ trends: Trends, period: TrendsPeriod, day: Date?
  ) -> some View {
    // A starting timer moves nothing: its band always counts.
    let reserve = store.summary?.openNursing == nil ? Pebble.Size.Trends.stopReserve : 0
    return GrowthSummary(
      navigation: $navigation, trends: trends, log: growth.number, period: period,
      since: growth.since, day: day, now: now, text: text,
      room: CGSize(width: room.width, height: max(room.height - reserve, 0)),
      hint: PercentileHint(
        birth: store.birth, hasMeasurement: trends.firstMeasurement != nil, hidden: hintHidden),
      saveFailed: store.birth.saveFailed, focus: $focus,
      openHint: { birthDetail = $0 }, hideHint: { hintHidden = true })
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
    /// Another number for another log.
    let number: Int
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
    let trends = Report.timed(.groupTrends) {
      Report.size(.entries, entries.count)
      return Trends(entries: entries, calendar: calendar)
    }
    let complete = details.birthDate != nil && details.sex != nil
    let percentiles = Report.timed(.calculateTrends) {
      (complete ? PercentileText.table : nil).flatMap {
        GrowthPercentiles(table: $0, details: details, entries: entries, calendar: calendar)
      }
    }
    let log = Log(
      trends: trends, percentiles: percentiles,
      since: [details.birthDate?.start(in: calendar), trends.firstMeasurement]
        .compactMap(\.self).min(),
      number: (self.log?.number ?? 0) + 1)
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
  let value: String?
  let showAll: (() -> Void)?
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let stacked = typeSize.isAccessibilitySize
    let layout =
      stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout())
    layout {
      VStack(alignment: .leading, spacing: 0) {
        Text(title).font(Pebble.TypeStyle.trendsLabel.weight(.bold))
        if let value {
          Text(value).font(Pebble.TypeStyle.pillLabel).foregroundStyle(palette.textSecondary)
        }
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
