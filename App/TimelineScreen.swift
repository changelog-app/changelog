import Core
import SwiftUI

struct TimelineScreen: View {
  private enum Sheet: Identifiable {
    case picker
    case creation(LogPicker.Kind)
    case edit(TimelineEntry)

    var id: String {
      switch self {
      case .picker: "picker"
      case .creation(let kind): kind.rawValue
      case .edit(let entry): entry.id.uuidString
      }
    }
  }

  let store: QuickLogStore
  let now: Date
  let account: AccountHolder
  @Environment(\.calendar) private var calendar
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast
  var preferences = SettingsPreferences()
  @AccessibilityFocusState private var focusedEntry: UUID?
  @State private var focusRequest: UUID?
  @State private var highlight: (entryID: UUID, stamp: UUID)?
  @State private var sheet: Sheet?
  @State private var showCaregivers = false

  var body: some View {
    Group {
      if scenePhase == .active {
        journalContent
          .navigationTitle("Timeline")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
              Button("Add entry", systemImage: "plus") {
                sheet = .picker
              }
              .labelStyle(.iconOnly)
              .accessibilityIdentifier("addEntry")
              .accessibilityHint("Choose what to log")
              .accessibilityShowsLargeContentViewer { Label("Add entry", systemImage: "plus") }
              .disabled(store.phase != .ready)
            }
          }
      } else {
        palette.background.ignoresSafeArea().accessibilityHidden(true)
          .toolbar(.hidden, for: .navigationBar)
      }
    }
    .navigationDestination(isPresented: $showCaregivers) {
      if let flow = account.caregiverFlow { CaregiversScreen(flow: flow, store: store) }
    }
    .onChange(of: showCaregivers) { _, showing in if showing { store.leaveUndoTab() } }
    .routedLogSheet(item: $sheet) { sheet in
      switch sheet {
      case .picker: LogPicker(store: store) { self.sheet = .creation($0) }
      case .creation(let kind): LogDestination(store: store, kind: kind)
      case .edit(let entry):
        EntryEditor(store: store, entry: entry)
          .presentationDetents([.large])
          .presentationBackground(palette.background)
      }
    }
  }

  private var journalContent: some View {
    ScrollViewReader { scroll in
      ScrollView {
        VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapTimeline) {
          if typeSize.isAccessibilitySize { JournalNotices(store: store) }
          JournalSyncNotice(
            store: store, flow: account.caregiverFlow, showCaregivers: $showCaregivers)
          let openIDs = Set(
            [store.summary?.openNursing?.id, store.summary?.openPump?.id].compactMap { $0 })
          ForEach(store.entries.filter { openIDs.contains($0.id) }) { entry in
            VStack(spacing: 0) {
              entryButton(entry, running: true).id(entry.id)
              if entry.id == store.summary?.openNursing?.id {
                switchButton(id: entry.id, current: store.summary?.openSide)
              }
            }
            .background(palette.surfaceRecessed)
          }
          if !typeSize.isAccessibilitySize { JournalNotices(store: store) }
          if let summary = store.summary {
            NewerEntriesNotice(store: store, timeline: true)
            if store.entries.isEmpty, store.newerEntriesMessage == nil {
              Text("No entries yet.").font(Pebble.TypeStyle.meta)
                .padding(.horizontal, Pebble.Spacing.readingInset)
            } else if !store.entries.isEmpty {
              let prediction = summary.nextFeedEstimate(
                preference: preferences.estimatePreference, now: store.estimateNow,
                calendar: calendar)
              ForEach(TimelineDays.group(store.entries, now: now, calendar: calendar)) { day in
                dayRows(day, runningIDs: openIDs, estimate: prediction.estimate, scroll: scroll)
              }
            }
          } else if store.phase != .unavailable {
            ProgressView("Opening journal").padding(.horizontal, Pebble.Spacing.readingInset)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, Pebble.Spacing.sectionGapTimeline)
      }
      .revealNewestFailure(store, using: scroll)
    }
    .safeAreaInset(edge: .bottom, spacing: 0) { JournalFeedback(store: store) }
    .foregroundStyle(palette.textPrimary)
    .task(id: highlight?.stamp) {
      guard let stamp = highlight?.stamp else { return }
      do {
        try await Task.sleep(for: Pebble.TimelineDayHeader.highlightDuration)
      } catch {
        return
      }
      guard highlight?.stamp == stamp else { return }
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { highlight = nil }
    }
  }

  private func switchButton(id: UUID, current: Side?) -> some View {
    NursingSwitchButton(current: current) { side in
      Task { _ = await store.save(.nursingSwitch(startID: id, side: side)) }
    }
    .padding(.horizontal, Pebble.Spacing.screenMargin)
    .padding(.bottom, 8)
    .disabled(store.phase != .ready)
  }

  private func dayRows(
    _ day: TimelineDay, runningIDs: Set<UUID>, estimate: NextFeedEstimate, scroll: ScrollViewProxy
  ) -> some View {
    let entries = day.rows.filter { !runningIDs.contains($0.id) }
    return LazyVStack(alignment: .leading, spacing: 0) {
      dayHeader(day, runningIDs: runningIDs, estimate: estimate, scroll: scroll)
      ForEach(TimelineSections.group(entries, now: now, calendar: calendar)) { section in
        Text(section.title)
          .textCase(.uppercase)
          .font(Pebble.TypeStyle.sectionHeader)
          .tracking(Pebble.TypeStyle.sectionHeaderTracking)
          .foregroundStyle(contrast == .increased ? palette.textPrimary : palette.textSecondary)
          .padding(.horizontal, Pebble.Spacing.readingInset)
          .padding(.vertical, 10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(palette.surfaceRecessed)
          .accessibilityAddTraits(.isHeader)
        ForEach(section.entries) { entry in
          entryButton(entry, running: false).id(entry.id)
        }
      }
    }
  }

  private func dayHeader(
    _ day: TimelineDay, runningIDs: Set<UUID>, estimate: NextFeedEstimate, scroll: ScrollViewProxy
  ) -> some View {
    let start = day.window.lowerBound
    let title = start.formatted(
      Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        .weekday(.wide).day().month(.wide))
    let counts = day.summary(runningIDs: runningIDs)
    let since = start.formatted(
      Date.FormatStyle(time: .shortened, timeZone: calendar.timeZone))
    let summary = day.isTonight ? String(localized: "Since \(since): \(counts)") : counts
    return VStack(alignment: .leading, spacing: Pebble.TimelineDayHeader.titleToSummary) {
      (day.isTonight ? Text("Tonight") : Text(title))
        .font(Pebble.TypeStyle.cardTitle)
        .accessibilityAddTraits(.isHeader)
      Text(summary)
        .font(Pebble.TypeStyle.meta)
        .foregroundStyle(palette.textSecondary)
        .accessibilityHidden(true)
      DayLine(
        day: day, now: now, runningIDs: runningIDs, runningStart: store.summary?.openNursing?.date,
        estimate: estimate, selectedID: highlight?.entryID, title: title, summary: summary
      ) { mark in
        if mark.isRunning {
          if store.phase == .ready { sheet = .edit(mark.entry) }
        } else {
          jump(to: mark.id, scroll: scroll, focus: false)
        }
      }
      .padding(
        .top, Pebble.TimelineDayHeader.summaryToLine - Pebble.TimelineDayHeader.titleToSummary
      )
      .accessibilityActions {
        if let newest = day.rows.max(by: { $0.value.date < $1.value.date }) {
          Button("Go to latest entry") { jump(to: newest.id, scroll: scroll, focus: true) }
        }
      }
    }
    .padding(.top, Pebble.TimelineDayHeader.top)
    .padding(.horizontal, Pebble.TimelineDayHeader.sides)
    .padding(.bottom, Pebble.TimelineDayHeader.bottom)
    .privacySensitive()
  }

  private func jump(to id: UUID, scroll: ScrollViewProxy, focus: Bool) {
    highlight = (id, UUID())
    withAnimation(reduceMotion || focus ? nil : .easeInOut(duration: 0.3)) {
      scroll.scrollTo(id, anchor: .center)
    }
    if focus { focusRequest = id }
  }

  private func entryButton(_ entry: TimelineEntry, running: Bool) -> some View {
    let highlighted = highlight?.entryID == entry.id
    let requestsFocus = focusRequest == entry.id
    return Button {
      sheet = .edit(entry)
    } label: {
      TimelineRow(
        item: entry, running: running,
        sync: RowSync(entry.id, in: store),
        unsent: store.unsentEntry(entry.id)
      )
      .background(highlighted ? palette.chipFill : Color.clear)
    }
    .buttonStyle(.plain)
    .accessibilityHint("Opens the entry")
    .accessibilityIdentifier("timelineRow")
    .accessibilityAddTraits(highlighted ? .isSelected : [])
    .accessibilityFocused($focusedEntry, equals: entry.id)
    .task(id: requestsFocus) {
      guard requestsFocus else { return }
      await Task.yield()
      guard !Task.isCancelled, focusRequest == entry.id else { return }
      focusedEntry = entry.id
      focusRequest = nil
    }
    .disabled(store.phase != .ready)
  }
}

struct TimelineRow: View {
  let item: TimelineEntry
  let running: Bool
  var showsDate = false
  var sync: RowSync?
  var unsent: (pending: Bool, savedAt: Date?) = (false, nil)
  @State private var graceCompleted: Date?
  @AppStorage("growthUnits") private var growthUnits: GrowthUnits = .metric
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .subheadline) private var timeWidth: CGFloat = 84
  private var entry: Entry { item.shownValue }

  var body: some View {
    let time = entry.date.formatted(date: showsDate ? .abbreviated : .omitted, time: .shortened)
    if running {
      let started = sync?.subtitle(after: "Started \(time)") ?? "Started \(time)"
      let spokenStart = sync == nil ? "\(started)." : started
      TimelineView(.periodic(from: entry.date, by: 1)) { context in
        #if DEBUG && targetEnvironment(simulator)
          let clock = QAHooks.dayLineFixture ? QAHooks.date(context.date) : context.date
        #else
          let clock = context.date
        #endif
        let seconds = max(0, Int(clock.timeIntervalSince(entry.date)))
        VStack(spacing: 4) {
          HStack(spacing: 12) {
            chip
            Text(title()).font(Pebble.TypeStyle.cardTitle)
          }
          Text(elapsed(seconds)).font(Pebble.TypeStyle.timelineElapsed)
            .foregroundStyle(palette.timer)
            .contentTransition(reduceMotion ? .identity : .numericText(countsDown: false))
            .animation(reduceMotion ? nil : .default, value: seconds)
          Text(started).font(Pebble.TypeStyle.rowSubtitleTimeline)
            .foregroundStyle(palette.textSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, Pebble.Spacing.readingInset)
        .padding(.vertical, 12)
        .frame(
          maxWidth: .infinity, minHeight: Pebble.Size.runningRowMinHeightTimeline
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title(spoken: true))
        .accessibilityValue(
          "\(Duration.seconds(seconds).formatted(.units(width: .wide))) elapsed. \(spokenStart)"
        )
        .accessibilityAddTraits(.updatesFrequently)
      }
    } else {
      let showUnsent =
        unsent.pending
        && (graceCompleted == unsent.savedAt
          || UnsentEntryIndicator.isVisible(savedAt: unsent.savedAt, now: .now))
      let stacked = typeSize.isAccessibilitySize || showsDate
      let stackedSplit = typeSize.isAccessibilitySize && item.nursingSplit != nil
      let layout =
        stackedSplit
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: Pebble.Spacing.rowChipToText))
        : AnyLayout(HStackLayout(spacing: Pebble.Spacing.rowChipToText))
      let stamp = Text(time).font(Pebble.TypeStyle.rowTrailingTime)
        .foregroundStyle(palette.textSecondary)
      layout {
        if !stacked {
          stamp.frame(width: timeWidth, alignment: .leading)
        }
        if stackedSplit {
          NursingBothSidesDot()
        } else {
          chip
        }
        VStack(alignment: .leading, spacing: 4) {
          Text(title()).font(Pebble.TypeStyle.rowTitleTimeline)
          if let nursingSplit = item.nursingSplit {
            NursingSplitDetail(split: nursingSplit)
              .font(Pebble.TypeStyle.rowSubtitleTimeline)
              .foregroundStyle(palette.textSecondary)
          }
          if let sync {
            Text(sync.subtitle())
              .font(Pebble.TypeStyle.rowSubtitleTimeline)
              .foregroundStyle(palette.textSecondary)
          }
          if stacked { stamp }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if showUnsent {
          Image(systemName: "icloud.slash")
            .font(Pebble.TypeStyle.meta)
            .foregroundStyle(palette.textSecondary)
            .accessibilityHidden(true)
        }
      }
      .padding(.horizontal, Pebble.Spacing.readingInset)
      .padding(.vertical, 4)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.rowMinHeightTimeline)
      .contentShape(Rectangle())
      .accessibilityElement(children: .combine)
      .accessibilityLabel(title(spoken: true))
      .accessibilityValue(
        (sync.map { "\(time). \($0.subtitle())" } ?? time)
          + (showUnsent ? (sync == nil ? ". Not synced yet" : " Not synced yet") : "")
      )
      .task(id: unsent.savedAt) {
        guard let savedAt = unsent.savedAt else { return }
        let delay = UnsentEntryIndicator.visibleAt(after: savedAt).timeIntervalSinceNow
        if delay > 0 {
          do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
        graceCompleted = savedAt
      }
    }
  }

  private func elapsed(_ seconds: Int) -> String {
    if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
    return "\(seconds / 3600)h \(String(format: "%02d", seconds / 60 % 60))m"
  }

  private func title(spoken: Bool = false) -> String {
    item.shownLogTitle(in: unit, growthUnits: growthUnits, spoken: spoken)
  }

  private var chip: some View {
    entry.timelineGlyph.resizable().scaledToFit()
      .frame(width: Pebble.Size.chipGlyphTimeline, height: Pebble.Size.chipGlyphTimeline)
      .foregroundStyle(palette.logButtonGlyph)
      .accessibilityHidden(true)
  }
}
