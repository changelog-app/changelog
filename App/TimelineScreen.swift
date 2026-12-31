import Core
import SwiftUI

/// Today's one list: the summary and log buttons as its first rows, then the Timeline.
struct TimelineScreen<Header: View>: View {
  let store: QuickLogStore
  let now: Date
  let routing: MainScreenRouting
  let clearance: ListClearance
  @Binding var sheet: QuickLogSheet?
  @ViewBuilder let header: Header
  @Environment(\.calendar) private var calendar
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
  @State private var height: CGFloat?
  @State private var space = FirstScreenSpace()
  @State private var highlight: (entryID: UUID, stamp: UUID)?
  @State private var amountSlide = TimelineAmountSlide()
  /// The days in the list. It keeps them until the app starts again or the log is erased.
  @State private var loadedWindow: TimelineWindow?
  @State private var reveal = TimelineReveal()
  @AccessibilityFocusState private var focusedDay: Date?
  @State private var dayFocusRequest: Date?

  var body: some View {
    let gap = Pebble.Spacing.sectionGapTimeline
    let shown = reveal.days { ShownDays(window, log: store.entries, now: now, calendar: calendar) }
    let layout = TimelineReveal.Layout(
      start: shown?.window.start,
      blank: reveal.blank(unloaded: shown?.unloaded, screen: space.visible ?? 0))
    return ScrollViewReader { scroll in
      List {
        Group {
          Color.clear.frame(height: FirstScreenSpace.topInset).id(Self.top)
            .accessibilityHidden(true)
          if typeSize.isAccessibilitySize {
            firstRows(gap: gap)
          } else {
            VStack(alignment: .leading, spacing: 0) { firstRows(gap: gap) }
              .frame(minHeight: space.rowHeight(accessibilitySize: false), alignment: .top)
          }
          let openIDs = runningIDs
          if let summary = store.summary {
            if !store.entries.isEmpty {
              let prediction = summary.nextFeedEstimate(
                preference: preferences.estimatePreference, now: now, calendar: calendar)
              if !typeSize.isAccessibilitySize {
                palette.surfaceRecessed.frame(height: FirstScreenSpace.peek)
                  .accessibilityHidden(true)
              }
              let days = shown?.days ?? []
              ForEach(days) { day in
                dayHeader(
                  day, runningIDs: openIDs, estimate: prediction.estimate, scroll: scroll
                )
                .overlay {
                  // Else its title shows cut in half beside the tab bar. VoiceOver keeps it.
                  if day.id == days.first?.id, !typeSize.isAccessibilitySize {
                    palette.background.opacity(space.atTop ? 1 : 0).allowsHitTesting(false)
                      .accessibilityHidden(true)
                  }
                }
                .padding(.top, day.id == days.first?.id ? 0 : gap)
                dayRows(day, runningIDs: openIDs, scroll: scroll)
              }
              if shown == nil { showEntriesRow(height: layout.blank) }
            }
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
      // The list ignores the height of a row far below the visible part, but not this margin.
      .contentMargins(.bottom, shown == nil ? gap : gap + layout.blank, for: .scrollContent)
      .accessibilityIdentifier("timelineList")
      .environment(\.listClearance, clearance)
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: {
        clearance.show($0)
        let height = $0.height
        updateSpace { $0.show(height: height) }
      }
      .onScrollGeometryChange(for: TimelineReveal.Place.self) {
        TimelineReveal.Place(
          offset: $0.contentOffset.y + $0.contentInsets.top,
          height: $0.containerSize.height - $0.contentInsets.top - $0.contentInsets.bottom,
          content: $0.contentSize.height - gap, layout: layout)
      } action: { old, place in
        follow(from: old, to: place, shown: shown)
      }
      .scrollIndicators(reveal.showsBar ? .automatic : .hidden)
      .scrollIndicatorsFlash(trigger: reveal.barFlashes)
      .onScrollGeometryChange(for: Bool.self) {
        $0.contentOffset.y + $0.contentInsets.top <= 1
      } action: { _, atTop in
        clearance.scroll(atTop: atTop)
        updateSpace { $0.scroll(atTop: atTop) }
      }
      .modifier(AmountSlideFeedback(slide: amountSlide))
      .revealNewestFailure(store, using: scroll, row: Self.top)
      .onChange(of: dayFocusRequest) { _, day in
        if let day { scroll.scrollTo(day, anchor: .top) }
      }
      .onChange(of: routing.topRequests) {
        withAnimation(routing.animatesTop && !reduceMotion ? .default : nil) {
          scroll.scrollTo(Self.top, anchor: .top)
        }
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      JournalFeedback(
        store: store, focusedOffer: undoFocusRequest,
        showsFailures: !typeSize.isAccessibilitySize, room: height
      ) { sheet = .edit($0, in: store) }
    }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.height
    } action: {
      height = $0
    }
    .foregroundStyle(palette.textPrimary)
    .onChange(of: shown?.window) { _, window in
      if let window { loadedWindow = window }
    }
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

  private var window: TimelineWindow {
    (loadedWindow ?? TimelineWindow(now: now, calendar: calendar))
      .filled(from: store.entries, calendar: calendar)
  }

  private var runningIDs: Set<UUID> {
    Set([store.summary?.openNursing?.id].compactMap { $0 })
  }

  private static var top: String { "top" }
}

private struct ShownDays {
  let window: TimelineWindow
  let loaded: TimelineWindow.Loaded
  let days: [TimelineDay]
  let unloaded: Int

  init(_ window: TimelineWindow, log: [TimelineEntry], now: Date, calendar: Calendar) {
    self.window = window
    loaded = window.loaded(from: log)
    days = TimelineDays.group(loaded.entries, now: now, calendar: calendar)
    unloaded = loaded.older == nil ? 0 : log.count - loaded.entries.count
  }
}

extension TimelineScreen {
  @ViewBuilder private func firstRows(gap: CGFloat) -> some View {
    header
    if store.summary != nil {
      NewerEntriesNotice(store: store, timeline: true).padding(.bottom, gap)
    }
  }

  /// Blank until the first scroll. VoiceOver and Switch Control can ask for the days here.
  private func showEntriesRow(height: CGFloat) -> some View {
    Color.clear.frame(height: height)
      .accessibilityElement()
      .accessibilityLabel("Show entries")
      .accessibilityIdentifier("showEntries")
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { showEntries() }
  }

  private func showEntries() {
    reveal.showDays()
    dayFocusRequest =
      TimelineDays.group(
        window.loaded(from: store.entries).entries, now: now, calendar: calendar
      ).first?.id
  }

  private func follow(
    from old: TimelineReveal.Place, to place: TimelineReveal.Place, shown: ShownDays?
  ) {
    var next = reveal
    let loadsOlder = next.scroll(
      from: old, to: place,
      loaded: shown.map { .init(start: $0.window.start, entries: $0.loaded.entries.count) })
    if next != reveal { reveal = next }
    if loadsOlder, let older = shown?.loaded.older {
      loadedWindow?.add(older, calendar: calendar)
    }
  }

  private func updateSpace(_ change: (inout FirstScreenSpace) -> Void) {
    let still = reduceMotion || space.visible == nil
    withAnimation(still ? nil : .spring(response: 0.4, dampingFraction: 0.9)) { change(&space) }
  }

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
        TimelineAmountRow(
          entry: entry, store: store, slide: amountSlide, open: { sheet = .edit(entry, in: store) },
          row: { entryButton(entry) }
        )
        .swipeToDelete(store.canDeleteFromTimeline(entry.id)) {
          remove(entry, scroll: scroll)
        }
      }
    }
  }

  private func remove(_ entry: TimelineEntry, scroll: ScrollViewProxy) {
    let running = runningIDs
    let shown =
      TimelineDays.group(window.loaded(from: store.entries).entries, now: now, calendar: calendar)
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
        .accessibilityFocused($focusedDay, equals: day.id)
        .task(id: dayFocusRequest == day.id) {
          guard dayFocusRequest == day.id else { return }
          await Task.yield()
          guard !Task.isCancelled else { return }
          focusedDay = day.id
          dayFocusRequest = nil
        }
      Text(summary)
        .font(Pebble.TypeStyle.meta)
        .foregroundStyle(palette.textSecondary)
        .accessibilityHidden(true)
      DayLine(
        day: day, now: now, runningIDs: runningIDs, runningStart: store.summary?.openNursing?.date,
        estimate: estimate, selectedID: highlight?.entryID, title: title, summary: summary
      ) { mark in
        if mark.isRunning {
          if store.phase == .ready { sheet = .edit(mark.entry, in: store) }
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
    if let entry = store.entries.first(where: { $0.id == id }), entry.value.date < window.start {
      loadedWindow?.reach(entry, calendar: calendar)
      Task {
        // The list needs the new rows before it can scroll to one.
        await Task.yield()
        show(id, scroll: scroll, focus: focus)
      }
    } else {
      show(id, scroll: scroll, focus: focus)
    }
  }

  private func show(_ id: UUID, scroll: ScrollViewProxy, focus: Bool) {
    highlight = (id, UUID())
    withAnimation(reduceMotion || focus ? nil : .easeInOut(duration: 0.3)) {
      scroll.scrollTo(id, anchor: .center)
    }
    if focus { focusRequest = id }
  }

  private func entryButton(_ entry: TimelineEntry) -> some View {
    let highlighted = highlight?.entryID == entry.id
    let requestsFocus = focusRequest == entry.id
    return Button {
      guard !amountSlide.ownsTouch else { return }
      sheet = .edit(entry, in: store)
    } label: {
      TimelineRow(
        item: entry,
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
