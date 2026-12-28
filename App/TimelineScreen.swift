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
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
  var preferences = SettingsPreferences()
  @AccessibilityFocusState private var focusedEntry: UUID?
  @State private var focusRequest: UUID?
  @State private var undoFocusRequest: UUID?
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
    let gap = Pebble.Spacing.sectionGapTimeline
    return ScrollViewReader { scroll in
      List {
        Group {
          if typeSize.isAccessibilitySize {
            JournalNotices(store: store).padding(.bottom, gap).id("journalNotices")
          }
          JournalSyncNotice(
            store: store, flow: account.caregiverFlow, showCaregivers: $showCaregivers
          )
          .padding(.bottom, gap)
          let openIDs = runningIDs
          ForEach(store.entries.filter { openIDs.contains($0.id) }) { entry in
            VStack(spacing: 0) {
              entryButton(entry, running: true)
              if entry.id == store.summary?.openNursing?.id {
                switchButton(id: entry.id, current: store.summary?.openSide)
              }
            }
            .background(palette.surfaceRecessed)
            .padding(.bottom, gap)
          }
          if !typeSize.isAccessibilitySize { JournalNotices(store: store).padding(.bottom, gap) }
          if let summary = store.summary {
            NewerEntriesNotice(store: store, timeline: true).padding(.bottom, gap)
            if store.entries.isEmpty, store.newerEntriesMessage == nil {
              Text("No entries yet.").font(Pebble.TypeStyle.meta)
                .padding(.horizontal, Pebble.Spacing.readingInset)
            } else if !store.entries.isEmpty {
              let prediction = summary.nextFeedEstimate(
                preference: preferences.estimatePreference, now: store.estimateNow,
                calendar: calendar)
              let days = TimelineDays.group(store.entries, now: now, calendar: calendar)
              ForEach(days) { day in
                dayHeader(
                  day, runningIDs: openIDs, estimate: prediction.estimate, scroll: scroll
                )
                .padding(.top, day.id == days.first?.id ? 0 : gap)
                dayRows(day, runningIDs: openIDs, scroll: scroll)
              }
            }
          } else if store.phase != .unavailable {
            ProgressView("Opening journal").padding(.horizontal, Pebble.Spacing.readingInset)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
      }
      .listStyle(.plain)
      .listRowSpacing(0)
      .environment(\.defaultMinListRowHeight, 0)
      .scrollContentBackground(.hidden)
      .contentMargins(.bottom, gap, for: .scrollContent)
      .accessibilityIdentifier("timelineList")
      .revealNewestFailure(store, using: scroll, row: "journalNotices")
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      JournalFeedback(store: store, focusedOffer: undoFocusRequest)
    }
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

  private var runningIDs: Set<UUID> {
    Set([store.summary?.openNursing?.id, store.summary?.openPump?.id].compactMap { $0 })
  }

  private func switchButton(id: UUID, current: Side?) -> some View {
    NursingSwitchButton(current: current) { side in
      Task { _ = await store.save(.nursingSwitch(startID: id, side: side)) }
    }
    .padding(.horizontal, Pebble.Spacing.screenMargin)
    .padding(.bottom, 8)
    .disabled(store.phase != .ready)
  }
}

extension TimelineScreen {
  private func dayRows(
    _ day: TimelineDay, runningIDs: Set<UUID>, scroll: ScrollViewProxy
  ) -> some View {
    let entries = day.rows.filter { !runningIDs.contains($0.id) }
    return ForEach(TimelineSections.group(entries, now: now, calendar: calendar)) { section in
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
        entryButton(entry, running: false)
          .swipeToDelete(store.canDeleteFromTimeline(entry.id)) {
            remove(entry, scroll: scroll)
          }
      }
    }
  }

  private func remove(_ entry: TimelineEntry, scroll: ScrollViewProxy) {
    let running = runningIDs
    let shown =
      store.entries.filter { running.contains($0.id) }.map(\.id)
      + TimelineDays.group(store.entries, now: now, calendar: calendar)
      .flatMap(\.rows).map(\.id).filter { !running.contains($0) }
    Task {
      guard
        await store.correct(
          entry.id, replacement: nil, expecting: entry.value, eventID: UUID()),
        voiceOver || switchControl
      else { return }
      switch RemovalFocus.after(removing: entry.id, from: shown) {
      case .entry(let id):
        scroll.scrollTo(id)
        focusRequest = id
      case .undo: undoFocusRequest = store.activeUndo?.id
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
