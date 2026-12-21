import Core
import SwiftUI

struct BottleEntrySheet: View {
  let store: QuickLogStore
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.locale) private var locale
  @Environment(\.dismiss) private var dismiss
  @State private var initialized = false
  @State private var previousAmount: Volume?
  @State private var previousMilk: MilkType?
  @State private var amount = ""
  @State private var milk: MilkType?
  @State private var editingAmount = false
  @State private var selection = LogTimeSelection.now

  var body: some View {
    LogSheet(title: "Bottle", store: store, canCancel: true) {
      if initialized {
        MilkTypeControl(milk: $milk)
        AmountControl(
          amount: $amount, unit: $unit, kind: .bottle, validation: validation, caption: caption,
          fieldID: "bottleAmount", editing: $editingAmount,
          clearBottleDefaults: {
            amount = ""
            milk = nil
          })
        LogTimeStepper(field: .when, selection: $selection)
      } else if store.phase != .unavailable {
        ProgressView("Opening journal")
      }
    } actions: {
      SheetPrimaryButton(
        title: "Log bottle", id: "saveBottle",
        enabled: initialized && store.phase == .ready && validation.hint == nil
      ) {
        let id = UUID()
        let date = selection.date(at: LogSheetClock.now)
        let volume = validation.volume
        let milk = milk
        Task {
          let saved = await store.saveBottle(amount: volume, milk: milk, at: date, id: id)
          if saved || store.failures.contains(where: { $0.id == id }) {
            dismiss()
          }
        }
      }
    }
    .task {
      guard !initialized else { return }
      await store.refresh()
      loadDraftIfReady()
    }
    .onChange(of: store.phase) { loadDraftIfReady() }
  }

  private func loadDraftIfReady() {
    guard !initialized, store.phase == .ready else { return }
    if case .bottle(let last, _) = store.summary?.lastBottle?.kind {
      previousAmount = SheetVolume.suggested(last, in: unit)
      if let previousAmount { amount = SheetVolume.text(previousAmount, in: unit, locale: locale) }
    }
    previousMilk = store.lastMilkType
    milk = previousMilk
    initialized = true
  }

  private var validation: SheetVolume.Validation {
    if let previousAmount, previousAmount.unit == unit, matchesPreviousAmount {
      return .valid(previousAmount)
    }
    return SheetVolume.parse(amount, unit: unit, locale: locale)
  }

  private var matchesPreviousAmount: Bool {
    previousAmount.map { amount == SheetVolume.text($0, in: unit, locale: locale) } ?? false
  }

  private var caption: String? {
    let matchesMilk = previousMilk != nil && previousMilk == milk
    return matchesPreviousAmount || matchesMilk ? "Same as the last bottle" : nil
  }
}

struct PumpEntrySheet: View {
  enum Mode {
    case past, choice
    case afterStop(stop: CareEvent, start: Date)
    case addAmount(targetID: UUID, entry: TimelineEntry)
  }

  let mode: Mode
  let store: QuickLogStore
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.locale) private var locale
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dismiss) private var dismiss
  @State private var amount = ""
  @State private var minutes: Int?
  @State private var startTime = LogTimeSelection.now
  @State private var endTime = LogTimeSelection.now
  @State private var past = false
  @State private var editingAmount = false

  var body: some View {
    LogSheet(title: title, store: store, canCancel: !isAfterStop) {
      if case .choice = mode {
        SessionLogMode(past: $past, pastTitle: "Past pump")
      }
      if case .afterStop(let stop, let start) = mode {
        PumpStopNote(start: start, end: stop.date) { save(.stopUndone(stopID: stop.id)) }
      }
      if case .addAmount(_, let entry) = mode, case .pump(let end, _, _) = entry.value {
        Text("Ended \(end.formatted(date: .abbreviated, time: .shortened))")
          .font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
      }
      if !isStart {
        AmountControl(
          amount: $amount, unit: $unit, kind: .pump, validation: validation,
          suggestion: store.summary?.lastPumpAmount,
          caption: isPast ? "Total from both sides." : nil, fieldID: "pumpAmount",
          editing: $editingAmount)
      }
      if isPast {
        LogTimeStepper.LogDurationControl(minutes: $minutes)
        LogTimeStepper(field: .ended, selection: $endTime, duration: minutes, issue: timeIssue)
      } else if isStart {
        LogTimeStepper(field: .started, selection: $startTime, issue: timeIssue)
      }
    } actions: {
      TimelineView(.everyMinute) { _ in
        let now = LogSheetClock.now
        SheetPrimaryButton(
          title: isStart ? "Start pumping" : isPast ? "Log pump" : "Add amount",
          id: isStart ? "startPump" : isPast ? "savePump" : "addPumpAmount",
          enabled: store.phase == .ready
            && (isStart || (isPast && validation == .empty) || validation.volume != nil)
            && (!(isStart || isPast) || timeIssue(selection.date(at: now), now, nil) == nil)
        ) { submit() }
      }
      if isAfterStop {
        Button {
          dismiss()
        } label: {
          Text("Not now").font(Pebble.TypeStyle.pillLabel)
            .foregroundStyle(palette.textSecondary)
            .frame(maxWidth: .infinity, minHeight: Pebble.Size.SheetSecondary.height)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("skipPumpAmount")
        .disabled(store.phase == .working)
      }
    }
  }

  private var title: String { if case .past = mode { "Log a past pump" } else { "Pump" } }
  private var isStart: Bool { if case .choice = mode { !past } else { false } }
  private var isPast: Bool {
    switch mode {
    case .past: true
    case .choice: past
    default: false
    }
  }
  private var isAfterStop: Bool { if case .afterStop = mode { true } else { false } }
  private var selection: LogTimeSelection { isStart ? startTime : endTime }
  private var pumpKind: CareEvent.Kind {
    isStart
      ? .pumpStart
      : .pump(amount: validation.volume, duration: minutes.map { TimeInterval($0 * 60) })
  }

  private func timeIssue(_ date: Date, _ now: Date, _ through: Date?) -> String? {
    let entry: Entry =
      isStart
      ? .pumping(start: date)
      : .pump(end: date, amount: validation.volume, duration: minutes.map { TimeInterval($0 * 60) })
    return store.logSessionIssue(for: entry, through: through, now: now)?.logSheetMessage
  }

  private var validation: SheetVolume.Validation {
    SheetVolume.parse(amount, unit: unit, locale: locale)
  }

  private func submit() {
    let volume = validation.volume
    switch mode {
    case .past, .choice:
      let now = LogSheetClock.now
      let date = selection.date(at: now)
      guard timeIssue(date, now, nil) == nil else { return }
      save(pumpKind, at: date)
    case .afterStop(let stop, _):
      if let volume { save(.pumpAmount(stopID: stop.id, amount: volume)) }
    case .addAmount(let targetID, _):
      if let volume { save(.pumpAmount(stopID: targetID, amount: volume)) }
    }
  }

  private func save(_ kind: CareEvent.Kind, at date: Date = Date()) {
    let event = CareEvent(date: date, kind: kind)
    Task {
      if await store.save(event) || store.failures.contains(where: { $0.id == event.id }) {
        dismiss()
      }
    }
  }
}

private struct PumpStopNote: View {
  let start: Date
  let end: Date
  let undo: () -> Void
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    let seconds = end.timeIntervalSince(start)
    layout {
      Image(systemName: "checkmark")
        .foregroundStyle(palette.chipGlyph)
        .frame(width: 40, height: 40)
        .background(palette.chipFill, in: Circle())
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text("Pump saved, \(DurationText.compact(seconds: seconds))")
          .font(Pebble.TypeStyle.rowTitle)
          .accessibilityLabel("Pump saved, \(DurationText.spoken(seconds: seconds))")
        Text("\(interval). Add the amount now or later.")
          .font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      Button(action: undo) {
        Label("Undo", systemImage: "arrow.uturn.backward")
          .font(Pebble.TypeStyle.pillLabel)
          .padding(.horizontal, 12).frame(minHeight: 44)
      }
      .buttonStyle(PebbleButtonStyle())
      .accessibilityIdentifier("undoStop")
    }
    .padding(14)
    .pebbleRecessed(radius: Pebble.Size.SheetNote.radius)
  }

  private var interval: String {
    let formatter = DateIntervalFormatter()
    formatter.dateStyle = .none
    formatter.timeStyle = .short
    return formatter.string(from: start, to: end)
  }
}

struct SheetPrimaryButton: View {
  let title: String
  let id: String
  let enabled: Bool
  let action: () -> Void
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Button(action: action) {
      Text(title).font(Pebble.TypeStyle.logButtonLabel)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.SheetPrimary.height)
        .foregroundStyle(palette.stopLabel)
    }
    .buttonStyle(PebbleButtonStyle(stop: true))
    .disabled(!enabled)
    .opacity(enabled ? 1 : Pebble.Size.SheetPrimary.disabledOpacity)
    .accessibilityIdentifier(id)
  }
}

struct LogSheet<Content: View, Actions: View>: View {
  let title: String
  let store: QuickLogStore
  let canCancel: Bool
  var cancelLabel: LocalizedStringKey = "Cancel"
  @ViewBuilder let content: () -> Content
  @ViewBuilder let actions: () -> Actions
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.pebblePalette) private var palette
  @Environment(\.pebbleMode) private var mode
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.dismiss) private var dismiss
  @State private var contentHeight: CGFloat = 0
  @State private var footerHeight: CGFloat = 0
  @State private var capacity: CGSize = .zero
  private typealias Size = Pebble.Size.LogSheet

  private var requestedHeight: CGFloat {
    ceil(Size.header + contentHeight + footerHeight + Size.bottomAboveSafeArea)
  }

  private var fits: Bool {
    !typeSize.isAccessibilitySize && contentHeight > 0
      && requestedHeight < capacity.height
  }

  var body: some View {
    Group {
      if scenePhase == .active {
        NavigationStack {
          VStack(spacing: 0) {
            ScrollView {
              VStack(alignment: .leading, spacing: 18) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Pebble.Spacing.screenMargin)
                .padding(.top, 12)
                .disabled(store.phase != .ready)
                .onGeometryChange(
                  for: CGFloat.self, of: { $0.size.height }, action: { contentHeight = $0 })
            }
            .frame(maxHeight: fits ? contentHeight : .infinity)
            .scrollDismissesKeyboard(.interactively)
            if Actions.self != EmptyView.self {
              footer
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(
                  for: CGFloat.self, of: { $0.size.height }, action: { footerHeight = $0 })
            }
          }
          .padding(.bottom, Size.bottomAboveSafeArea)
          .frame(maxHeight: .infinity, alignment: .top)
          .background { sheetBackground }
          .foregroundStyle(palette.textPrimary)
          .navigationTitle(title)
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            if canCancel {
              ToolbarItem(placement: .cancellationAction) {
                Button {
                  dismiss()
                } label: {
                  Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(cancelLabel)
                .disabled(store.phase == .working)
              }
            }
          }
        }
        .onGeometryChange(
          for: CGSize.self, of: { $0.size },
          action: { size in
            if size.width != capacity.width || size.height > capacity.height { capacity = size }
          })
      } else {
        palette.background.ignoresSafeArea().accessibilityHidden(true)
      }
    }
    .overlay(alignment: .top) {
      if let edge = palette.sheetTopEdge { edge.frame(height: 1).allowsHitTesting(false) }
    }
    .presentationDetents(fits ? [.height(requestedHeight)] : [.large])
    .presentationDragIndicator(.visible)
    .presentationBackground(palette.sheetBackground)
    .interactiveDismissDisabled(store.phase == .working)
    .animation(sheetAnimation, value: fits ? requestedHeight : nil)
  }

  private var sheetAnimation: Animation? {
    mode.isStill(reduceMotion: reduceMotion)
      ? nil : .spring(response: 0.35, dampingFraction: 0.9)
  }

  private var footer: some View {
    VStack(spacing: 4) {
      if let banner = store.banner {
        switch banner {
        case .rejected, .unreadable:
          QuickLogBanner(banner: banner, phase: store.phase) {
            Task { await store.refresh() }
          }
        default: EmptyView()
        }
      }
      actions()
    }
    .padding(.horizontal, Pebble.Spacing.screenMargin)
    .padding(.top, Size.primaryGap)
  }

  private var sheetBackground: some View {
    palette.sheetBackground.overlay {
      if mode == .light && contrast != .increased && !reduceTransparency {
        Image(decorative: "PebbleGrain").resizable(resizingMode: .tile)
      }
    }.ignoresSafeArea().accessibilityHidden(true)
  }
}
