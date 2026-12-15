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
        if let summary = store.summary {
          if let first = store.entries.first, first.id == summary.openNursing?.id {
            entryButton(first, running: true)
              .pebbleRecessed(radius: Pebble.Radius.runningRowTimeline)
          }
          if store.entries.isEmpty {
            Text("No entries yet.").font(Pebble.TypeStyle.meta)
          } else {
            Text(daySummary)
              .font(Pebble.TypeStyle.meta)
              .foregroundStyle(palette.textSecondary)
            let finished = store.entries.filter { $0.id != summary.openNursing?.id }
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
    var diapers = 0
    for entry in store.entries where entry.value.date >= since {
      switch entry.value {
      case .bottle, .nursing: feeds += 1
      case .diaper: diapers += 1
      case .growth, .note: break
      }
    }
    let progress = store.summary?.openNursing == nil ? "" : ", 1 in progress"
    return "\(prefix) \(feeds) \(feeds == 1 ? "feed" : "feeds"), "
      + "\(diapers) \(diapers == 1 ? "diaper" : "diapers")\(progress)."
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
      TimelineRow(entry: entry.value, running: running)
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
          QuickLogBanner(banner: banner, phase: store.phase) {
            Task {
              if store.phase == .unavailable {
                await store.refresh()
              } else {
                _ = await store.retry()
              }
            }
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
}

struct TimelineRow: View {
  let entry: Entry
  let running: Bool
  var showsDate = false
  @AppStorage("growthUnits") private var growthUnits: GrowthUnits = .metric
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let time = entry.date.formatted(date: showsDate ? .abbreviated : .omitted, time: .shortened)
    if running {
      TimelineView(.periodic(from: entry.date, by: 1)) { context in
        let seconds = max(0, Int(context.date.timeIntervalSince(entry.date)))
        HStack(spacing: Pebble.Spacing.rowChipToText) {
          chip
          VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Pebble.TypeStyle.cardTitle)
            Text("\(elapsed(seconds)) elapsed").font(Pebble.TypeStyle.timelineElapsed)
              .contentTransition(reduceMotion ? .identity : .numericText(countsDown: false))
            Text("Started \(time)").font(Pebble.TypeStyle.rowSubtitleTimeline)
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
        .accessibilityLabel(title)
        .accessibilityValue(
          "\(Duration.seconds(seconds).formatted(.units(width: .wide))) elapsed. Started \(time)."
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
          Text(title)
            .font(Pebble.TypeStyle.rowTitleTimeline)
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(time).font(Pebble.TypeStyle.rowTrailingTime).foregroundStyle(palette.textSecondary)
        }
      }
      .padding(.horizontal, Pebble.Spacing.rowPaddingHorizontal)
      .padding(.vertical, 4)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.rowMinHeightTimeline)
      .contentShape(Rectangle())
      .accessibilityElement(children: .combine)
      .accessibilityLabel(title)
      .accessibilityValue(time)
    }
  }

  private func elapsed(_ seconds: Int) -> String {
    if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
    return "\(seconds / 3600)h \(String(format: "%02d", seconds / 60 % 60))m"
  }

  private var title: String {
    switch entry {
    case .bottle(_, let volume):
      return volume.map { "Bottle, \($0.value.formatted()) \($0.unit.displayName)" } ?? "Bottle"
    case .diaper(_, let kind): return "Diaper, \(kind.rawValue)"
    case .note(_, let text): return "Note: \(text)"
    case .growth(_, let measurement):
      let weightUnit = growthUnits.weightUnit
      let lengthUnit = growthUnits.lengthUnit
      return [
        measurement.weight.map {
          "Weight \(quantity($0.value, $0.unit.symbol, as: $0.value(in: weightUnit), weightUnit.symbol))"
        },
        measurement.length.map {
          "Length \(quantity($0.value, $0.unit.symbol, as: $0.value(in: lengthUnit), lengthUnit.symbol))"
        },
        measurement.headCircumference.map {
          "Head circumference \(quantity($0.value, $0.unit.symbol, as: $0.value(in: lengthUnit), lengthUnit.symbol))"
        },
      ].compactMap { $0 }.joined(separator: ", ")
    case .nursing(let start, let end, let side):
      var text = "Nursing"
      if let side {
        text += ", \(side.rawValue)"
        if running { text += side == .both ? " sides" : " side" }
      }
      if let end {
        let minutes = max(0, Int(end.timeIntervalSince(start)) / 60)
        text += minutes >= 60 ? ", \(minutes / 60) h \(minutes % 60) min" : ", \(minutes) min"
      }
      return text
    }
  }

  private func quantity(_ raw: Double, _ unit: String, as converted: Double, _ target: String)
    -> String
  {
    if unit == target || !converted.isFinite || converted == 0 {
      return "\(raw.formatted(.number.precision(.significantDigits(1...15)))) \(unit)"
    }
    return "\(converted.formatted(.number.precision(.significantDigits(1...4)))) \(target)"
  }

  private var chip: some View {
    let image: Image =
      switch entry {
      case .bottle: Image("glyph-bottle")
      case .diaper: Image("glyph-diaper")
      case .note: Image(systemName: "note.text")
      case .growth: Image(systemName: "ruler")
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
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    if let open = store.summary?.openNursing {
      let gap = Pebble.Spacing.accessoryButtonGap
      let layout =
        typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(spacing: gap)) : AnyLayout(HStackLayout(spacing: gap))
      let side: Side = store.summary?.openSide == .left ? .right : .left
      layout {
        Button {
          Task { _ = await store.save(.nursingSwitch(startID: open.id, side: side)) }
        } label: {
          face("Switch to \(side.rawValue)", symbol: "arrow.left.arrow.right")
            .foregroundStyle(palette.textPrimary)
            .overlay { Capsule().strokeBorder(palette.estimateOutline, lineWidth: 1.5) }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("switchSide")
        Button {
          Task { _ = await store.save(.nursingStop(startID: open.id)) }
        } label: {
          face("Stop nursing", symbol: "stop.fill").foregroundStyle(palette.stopLabel)
        }
        .buttonStyle(PebbleButtonStyle(fill: palette.stopFill))
        .accessibilityHint("Ends and saves the feed")
        .accessibilityIdentifier("stopNursing")
      }
      .padding(Pebble.Spacing.accessoryInnerPadding)
      .disabled(store.phase != .ready)
    }
  }

  private func face(_ title: String, symbol: String) -> some View {
    Label(title, systemImage: symbol)
      .font(Pebble.TypeStyle.pillLabel)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 4)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.accessoryButtonHeight)
      .contentShape(Capsule())
  }
}
