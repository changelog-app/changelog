import Core
import SwiftUI

struct TimelineScreen: View {
  let store: QuickLogStore
  let now: Date
  @Environment(\.calendar) private var calendar
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.pebblePalette) private var palette
  @State private var selection: TimelineEntry?
  @State private var creation: EntryEditor.Creation?

  var body: some View {
    Group {
      if scenePhase == .active {
        journalContent
          .navigationTitle("Timeline")
          .navigationBarTitleDisplayMode(.large)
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
    ScrollView {
      VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapTimeline) {
        if store.syncEnabled, store.summary != nil {
          VStack(alignment: .leading, spacing: 2) {
            daySummaryText
            SyncSummaryLine(store: store, timeline: true)
          }
        }
        let openIDs = [store.summary?.openNursing?.id, store.summary?.openPump?.id].compactMap {
          $0
        }
        ForEach(store.entries.filter { openIDs.contains($0.id) }) { entry in
          VStack(alignment: .leading, spacing: 0) {
            entryButton(entry, running: true)
            if entry.id == store.summary?.openNursing?.id {
              switchButton(id: entry.id, current: store.summary?.openSide)
            }
          }
          .pebbleRecessed(radius: Pebble.Radius.runningRowTimeline)
        }
        FailedEntryBanners(store: store)
        if store.summary != nil {
          if store.entries.isEmpty {
            Text("No entries yet.").font(Pebble.TypeStyle.meta)
          } else {
            if !store.syncEnabled { daySummaryText }
            let finished = store.entries.filter { !openIDs.contains($0.id) }
            if !finished.isEmpty {
              tray(finished)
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
    .safeAreaInset(edge: .bottom, spacing: 0) { JournalFeedback(store: store) }
    .foregroundStyle(palette.textPrimary)
  }

  private var daySummary: String {
    let midnight = calendar.startOfDay(for: now)
    let hour = calendar.component(.hour, from: now)
    var since = midnight
    var prefix = now.formatted(.dateTime.weekday(.wide).day().month(.wide)) + "."
    let evening = calendar.nextDate(
      after: now.addingTimeInterval(1), matching: DateComponents(hour: 20, minute: 0, second: 0),
      matchingPolicy: .nextTime, direction: .backward)
    if hour >= 20 || hour < 6, let evening {
      since = evening
      prefix = "Since \(evening.formatted(date: .omitted, time: .shortened)):"
    }

    var feeds = 0
    var pumps = 0
    var diapers = 0
    for entry in store.entries where entry.value.date >= since {
      switch entry.value {
      case .bottle, .nursing: feeds += 1
      case .pump, .pumping: pumps += 1
      case .diaper: diapers += 1
      case .growth, .note: break
      }
    }
    let count = [store.summary?.openNursing, store.summary?.openPump].compactMap { $0 }.count
    let progress = count == 0 ? "" : ", \(count) in progress"
    let pumpCount = pumps == 0 ? "" : "\(pumps) \(pumps == 1 ? "pump" : "pumps"), "
    return "\(prefix) \(feeds) \(feeds == 1 ? "feed" : "feeds"), "
      + pumpCount + "\(diapers) \(diapers == 1 ? "diaper" : "diapers")\(progress)."
  }

  private var daySummaryText: some View {
    Text(daySummary).font(Pebble.TypeStyle.meta).foregroundStyle(palette.textSecondary)
  }

  private func switchButton(id: UUID, current: Side?) -> some View {
    let side: Side = current == .left ? .right : .left
    return Button {
      Task { _ = await store.save(.nursingSwitch(startID: id, side: side)) }
    } label: {
      Label("Switch to \(side.rawValue)", systemImage: "arrow.left.arrow.right")
        .font(Pebble.TypeStyle.pillLabel)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.TimelineSwitchInRow.height)
    }
    .buttonStyle(PebbleButtonStyle())
    .padding(.leading, Pebble.Size.TimelineSwitchInRow.leadingInset)
    .padding(.trailing, 12)
    .padding(.bottom, 8)
    .accessibilityIdentifier("switchSide")
    .disabled(store.phase != .ready)
  }

  private func tray(_ entries: [TimelineEntry]) -> some View {
    LazyVStack(alignment: .leading, spacing: 0) {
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
          if entry.id != section.entries.first?.id {
            Rectangle().fill(palette.separator).frame(height: Pebble.Size.separator)
              .padding(.leading, Pebble.Spacing.separatorLeadingInset)
              .accessibilityHidden(true)
          }
          entryButton(entry, running: false)
        }
      }
    }
    .padding(.vertical, Pebble.Spacing.trayPaddingVertical)
    .pebbleRecessed(radius: Pebble.Radius.tray)
  }

  private func entryButton(_ entry: TimelineEntry, running: Bool) -> some View {
    Button {
      selection = entry
    } label: {
      TimelineRow(
        entry: entry.value, running: running, sync: RowSync(entry.id, in: store))
    }
    .buttonStyle(.plain)
    .accessibilityHint("Opens the entry")
    .accessibilityIdentifier("timelineRow")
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
        let seconds = max(0, Int(context.date.timeIntervalSince(entry.date)))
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
    let image: Image =
      switch entry {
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
    return image.resizable().scaledToFit()
      .frame(width: Pebble.Size.chipGlyphTimeline, height: Pebble.Size.chipGlyphTimeline)
      .foregroundStyle(palette.chipGlyph)
      .frame(width: Pebble.Size.chipTimeline, height: Pebble.Size.chipTimeline)
      .background(palette.chipFill, in: Circle())
      .accessibilityHidden(true)
  }
}

struct RunningFeedAccessory: View {
  let store: QuickLogStore
  var includesSwitch = false
  @Environment(\.dynamicTypeSize) private var typeSize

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
      let destination: Side = summary.openSide == .left ? .right : .left
      NursingSwitchButton(destination: destination) {
        Task { _ = await store.save(.nursingSwitch(startID: open.id, side: destination)) }
      }
    }
  }
}
