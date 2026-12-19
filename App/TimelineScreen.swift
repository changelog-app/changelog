import Core
import SwiftUI

struct TimelineScreen: View {
  let store: QuickLogStore
  let now: Date
  @Environment(\.calendar) private var calendar
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.pebblePalette) private var palette
  @Environment(\.pebbleMode) private var mode
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast
  private var preferences = SettingsPreferences()
  @AccessibilityFocusState private var focusedEntry: UUID?
  @State private var focusRequest: UUID?
  @State private var highlight: (entryID: UUID, stamp: UUID)?
  @State private var selection: TimelineEntry?
  @State private var creation: EntryEditor.Creation?

  var body: some View {
    Group {
      if scenePhase == .active {
        journalContent
          .navigationTitle("Timeline")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
              Menu {
                Button("Add note") { creation = .note }
                Button("Add measurement") { creation = .measurement }
              } label: {
                Label("Add entry", systemImage: "plus")
              }
              .accessibilityIdentifier("addEntry")
              .disabled(store.phase != .ready)
            }
          }
      } else {
        palette.background.ignoresSafeArea().accessibilityHidden(true)
          .toolbar(.hidden, for: .navigationBar)
      }
    }
    .sheet(item: $creation) { kind in
      EntryEditor(store: store, creating: kind)
        .presentationBackground(palette.background)
    }
    .sheet(item: $selection) { entry in
      EntryEditor(store: store, entry: entry)
        .presentationBackground(palette.background)
    }
  }

  private var journalContent: some View {
    ScrollViewReader { scroll in
      ScrollView {
        VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapTimeline) {
          if store.syncEnabled, store.summary != nil {
            SyncSummaryLine(store: store, timeline: true)
          }
          let openIDs = Set(
            [store.summary?.openNursing?.id, store.summary?.openPump?.id].compactMap {
              $0
            })
          ForEach(store.entries.filter { openIDs.contains($0.id) }) { entry in
            VStack(alignment: .leading, spacing: 0) {
              entryButton(entry, running: true).id(entry.id)
              if entry.id == store.summary?.openNursing?.id {
                switchButton(id: entry.id, current: store.summary?.openSide)
              }
            }
            .pebbleRecessed(radius: Pebble.Radius.runningRowTimeline)
          }
          FailedEntryBanners(store: store)
          if let summary = store.summary {
            if store.entries.isEmpty {
              Text("No entries yet.").font(Pebble.TypeStyle.meta)
            } else {
              let estimate = summary.nextFeedEstimate(intervalMinutes: preferences.intervalMinutes)
              ForEach(TimelineDays.group(store.entries, now: now, calendar: calendar)) { day in
                tray(day, runningIDs: openIDs, estimate: estimate, scroll: scroll)
              }
            }
          } else if store.phase != .unavailable {
            ProgressView("Opening journal")
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Pebble.Spacing.screenMargin)
        .padding(.vertical, Pebble.Spacing.sectionGapTimeline)
      }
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
      withAnimation(isStill ? nil : .easeOut(duration: 0.2)) { highlight = nil }
    }
  }

  private var isStill: Bool {
    mode.isStill(reduceMotion: reduceMotion)
  }

  private func switchButton(id: UUID, current: Side?) -> some View {
    NursingSwitchButton(current: current, fillsWidth: true) { side in
      Task { _ = await store.save(.nursingSwitch(startID: id, side: side)) }
    }
    .padding(.leading, Pebble.Size.TimelineSwitchInRow.leadingInset)
    .padding(.trailing, 12)
    .padding(.bottom, 8)
    .disabled(store.phase != .ready)
  }

  private func tray(
    _ day: TimelineDay, runningIDs: Set<UUID>, estimate: NextFeedEstimate, scroll: ScrollViewProxy
  ) -> some View {
    let entries = day.rows.filter { !runningIDs.contains($0.id) }
    LazyVStack(alignment: .leading, spacing: 0) {
      dayHeader(day, runningIDs: runningIDs, estimate: estimate, scroll: scroll)
      Rectangle().fill(palette.separator).frame(height: Pebble.Size.separator)
        .accessibilityHidden(true)
      ForEach(TimelineSections.group(entries, now: now, calendar: calendar)) { section in
        Text(section.title)
          .textCase(.uppercase)
          .font(Pebble.TypeStyle.sectionHeader)
          .tracking(Pebble.TypeStyle.sectionHeaderTracking)
          .foregroundStyle(palette.textSecondary)
          .padding(.leading, Pebble.Spacing.sectionHeaderLeading)
          .padding(.top, Pebble.Spacing.sectionHeaderTop)
          .padding(.bottom, Pebble.Spacing.sectionHeaderBottom)
          .accessibilityAddTraits(.isHeader)
        ForEach(section.entries) { entry in
          VStack(spacing: 0) {
            if entry.id != section.entries.first?.id {
              Rectangle().fill(palette.separator).frame(height: Pebble.Size.separator)
                .padding(.leading, Pebble.Spacing.separatorLeadingInset)
                .accessibilityHidden(true)
            }
            entryButton(entry, running: false)
          }
          .id(entry.id)
        }
      }
    }
    .padding(.bottom, Pebble.Spacing.trayPaddingVertical)
    .pebbleRecessed(radius: Pebble.Radius.tray)
    .overlay {
      if contrast == .increased, mode != .light {
        RoundedRectangle(cornerRadius: Pebble.Radius.tray, style: .continuous)
          .strokeBorder(palette.separator, lineWidth: Pebble.Size.separator)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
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
          if store.phase == .ready { selection = mark.entry }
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
    withAnimation(isStill || focus ? nil : .easeInOut(duration: 0.3)) {
      scroll.scrollTo(id, anchor: .center)
    }
    if focus { focusRequest = id }
  }

  private func entryButton(_ entry: TimelineEntry, running: Bool) -> some View {
    let highlighted = highlight?.entryID == entry.id
    let requestsFocus = focusRequest == entry.id
    return Button {
      selection = entry
    } label: {
      TimelineRow(
        entry: entry.value, running: running, sync: RowSync(entry.id, in: store)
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

extension EntryEditor.Creation: Identifiable {
  var id: Self { self }
}

struct JournalFeedback: View {
  let store: QuickLogStore
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    if store.banner != nil || store.undoEntry != nil {
      VStack(spacing: 4) {
        if let banner = store.banner {
          QuickLogBanner(
            banner: banner, phase: store.phase,
            savedStatus: store.resultID.flatMap { store.syncStatus(for: $0) },
            undoStop: undoNursingStop
          ) {
            Task { await store.refresh() }
          }
        }
        if let entry = store.undoEntry {
          let reason = store.validation(for: entry.id, replacement: entry.value)
          Button("Undo removal") { Task { _ = await store.undo() } }
            .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
            .frame(minHeight: Pebble.Size.minTapTarget)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("entryUndo")
            .disabled(store.phase != .ready || reason != nil)
          if let reason { Text(reason).font(.footnote) }
        }
      }
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.vertical, 4)
      .foregroundStyle(palette.textPrimary)
      .background(palette.background)
    }
  }

  private var undoNursingStop: (() -> Void)? {
    guard case .saved(let event) = store.banner, case .nursingStop = event.kind else { return nil }
    return { Task { _ = await store.save(.stopUndone(stopID: event.id)) } }
  }
}

struct TimelineRow: View {
  let entry: Entry
  let running: Bool
  var showsDate = false
  var sync: RowSync?
  @AppStorage("growthUnits") private var growthUnits: GrowthUnits = .metric
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.pebbleMode) private var mode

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
        let still = mode.isStill(reduceMotion: reduceMotion)
        HStack(spacing: Pebble.Spacing.rowChipToText) {
          chip
          VStack(alignment: .leading, spacing: 2) {
            Text(title()).font(Pebble.TypeStyle.cardTitle)
            Text("\(elapsed(seconds)) elapsed").font(Pebble.TypeStyle.timelineElapsed)
              .contentTransition(still ? .identity : .numericText(countsDown: false))
              .animation(still ? nil : .default, value: seconds)
            Text(started).font(Pebble.TypeStyle.rowSubtitleTimeline)
              .foregroundStyle(palette.textSecondary)
          }
        }
        .padding(8)
        .padding(.leading, 4)
        .frame(
          maxWidth: .infinity, minHeight: Pebble.Size.runningRowMinHeightTimeline,
          alignment: .leading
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
      let layout =
        typeSize.isAccessibilitySize || showsDate
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
      HStack(spacing: Pebble.Spacing.rowChipToText) {
        chip
        layout {
          VStack(alignment: .leading, spacing: 2) {
            Text(title()).font(Pebble.TypeStyle.rowTitleTimeline)
            if let sync {
              Text(sync.subtitle())
                .font(Pebble.TypeStyle.rowSubtitleTimeline)
                .foregroundStyle(palette.textSecondary)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          Text(time).font(Pebble.TypeStyle.rowTrailingTime).foregroundStyle(palette.textSecondary)
        }
      }
      .padding(.horizontal, Pebble.Spacing.rowPaddingHorizontal)
      .padding(.vertical, 4)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.rowMinHeightTimeline)
      .contentShape(Rectangle())
      .accessibilityElement(children: .combine)
      .accessibilityLabel(title(spoken: true))
      .accessibilityValue(sync.map { "\(time). \($0.subtitle())" } ?? time)
    }
  }

  private func elapsed(_ seconds: Int) -> String {
    if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
    return "\(seconds / 3600)h \(String(format: "%02d", seconds / 60 % 60))m"
  }

  private func title(spoken: Bool = false) -> String {
    entry.logTitle(in: unit, growthUnits: growthUnits, spoken: spoken)
  }

  private var chip: some View {
    entry.timelineGlyph.resizable().scaledToFit()
      .frame(width: Pebble.Size.chipGlyphTimeline, height: Pebble.Size.chipGlyphTimeline)
      .foregroundStyle(palette.chipGlyph)
      .frame(width: Pebble.Size.chipTimeline, height: Pebble.Size.chipTimeline)
      .background(palette.chipFill, in: Circle())
      .accessibilityHidden(true)
  }
}

extension Entry {
  var timelineGlyph: Image {
    switch self {
    case .bottle: Image("glyph-bottle")
    case .diaper: Image("glyph-diaper")
    case .note: Image(systemName: "note.text")
    case .growth: Image(systemName: "ruler")
    case .pump, .pumping: Image("glyph-pump")
    case .nursing(_, _, .right): Image("glyph-nurseR")
    case .nursing(_, _, .left): Image("glyph-nurse")
    case .nursing(_, _, .both): Image(systemName: "circle.fill")
    case .nursing(_, _, nil): Image(systemName: "circle")
    }
  }
}

struct RunningFeedAccessory: View {
  let store: QuickLogStore
  var includesSwitch = false
  @Environment(\.dynamicTypeSize) private var typeSize

  func pinnedFeedTray() -> some View {
    frame(maxWidth: .infinity)
      .pebbleRecessed(radius: Pebble.Radius.tray)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("pinnedTray")
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.vertical, Pebble.Spacing.accessoryButtonGap)
  }

  var body: some View {
    if let summary = store.summary {
      let gap = Pebble.Spacing.accessoryButtonGap
      Group {
        if typeSize.isAccessibilitySize {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: gap) { slots(summary) }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: gap) { slots(summary) }
          }
        } else {
          HStack(spacing: gap) { slots(summary) }
        }
      }
      .padding(Pebble.Spacing.accessoryInnerPadding)
      .disabled(store.phase != .ready)
    }
  }

  @ViewBuilder private func slots(_ summary: Summary) -> some View {
    if !typeSize.isAccessibilitySize || summary.openNursing != nil {
      SessionSlot(kind: .nursing, store: store, accessory: true, showPastPump: {})
    }
    if !typeSize.isAccessibilitySize || summary.openPump != nil {
      SessionSlot(kind: .pump, store: store, accessory: true) {
        store.timelinePastPumpPresented = true
      }
    }
    if includesSwitch, let open = summary.openNursing {
      NursingSwitchButton(current: summary.openSide) { side in
        Task { _ = await store.save(.nursingSwitch(startID: open.id, side: side)) }
      }
    }
  }
}
