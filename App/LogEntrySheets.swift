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

  var body: some View {
    LogSheet(title: "Bottle", store: store, canCancel: true) {
      if initialized {
        MilkTypeControl(milk: $milk)
        AmountControl(
          amount: $amount, unit: $unit, kind: .bottle, validation: validation, caption: caption,
          fieldID: "bottleAmount", editing: $editingAmount)
      } else if store.phase != .unavailable {
        ProgressView("Opening journal")
      }
    } actions: {
      SheetPrimaryButton(
        title: "Log bottle", id: "saveBottle",
        enabled: initialized && store.phase == .ready && validation.hint == nil
      ) {
        let event = CareEvent(kind: .bottle(amount: validation.volume, milk: milk))
        Task {
          if await store.save(event) || store.failures.contains(where: { $0.id == event.id }) {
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
    case past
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
  @State private var ended: Date?
  @State private var editingAmount = false
  @State private var timeError: String?

  var body: some View {
    LogSheet(title: isPast ? "Log a past pump" : "Pump", store: store, canCancel: !isAfterStop) {
      if case .afterStop(let stop, let start) = mode {
        PumpStopNote(start: start, end: stop.date) { save(.stopUndone(stopID: stop.id)) }
      }
      if case .addAmount(_, let entry) = mode, case .pump(let end, _, _) = entry.value {
        Text("Ended \(end.formatted(date: .abbreviated, time: .shortened))")
          .font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
      }
      AmountControl(
        amount: $amount, unit: $unit, kind: .pump, validation: validation,
        suggestion: store.summary?.lastPumpAmount,
        caption: isPast ? "Total from both sides." : nil, fieldID: "pumpAmount",
        editing: $editingAmount)
      if isPast {
        PumpTimeControl(minutes: $minutes, ended: $ended)
        if let timeError {
          Label(timeError, systemImage: "exclamationmark.circle").font(Pebble.TypeStyle.rowSubtitle)
        }
      }
    } actions: {
      SheetPrimaryButton(
        title: isPast ? "Log pump" : "Add amount", id: isPast ? "savePump" : "addPumpAmount",
        enabled: store.phase == .ready
          && ((isPast && validation == .empty) || validation.volume != nil)
      ) { submit() }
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
    .onChange(of: ended) { timeError = nil }
  }

  private var isPast: Bool { if case .past = mode { true } else { false } }
  private var isAfterStop: Bool { if case .afterStop = mode { true } else { false } }
  private var validation: SheetVolume.Validation {
    SheetVolume.parse(amount, unit: unit, locale: locale)
  }

  private func submit() {
    let volume = validation.volume
    switch mode {
    case .past:
      let now = Date()
      let date = ended ?? now
      guard PumpTimeControl.range(at: now).contains(date) else {
        timeError = "Choose an end time in the last 24 hours."
        return
      }
      save(.pump(amount: volume, duration: minutes.map { TimeInterval($0 * 60) }), at: date)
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
    let duration = Int(max(0, end.timeIntervalSince(start)) / 60)
    layout {
      Image(systemName: "checkmark")
        .foregroundStyle(palette.chipGlyph)
        .frame(width: 40, height: 40)
        .background(palette.chipFill, in: Circle())
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text("Pump saved, \(duration) min").font(Pebble.TypeStyle.rowTitle)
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

private struct PumpTimeControl: View {
  @Binding var minutes: Int?
  @Binding var ended: Date?
  @State private var picking = false
  @Environment(\.calendar) private var calendar
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  static func range(at now: Date) -> ClosedRange<Date> {
    now.addingTimeInterval(-24 * 60 * 60)...now
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      SheetSectionLabel("DURATION AND TIME")
      row {
        Text("Duration").font(Pebble.TypeStyle.rowTitle)
        Spacer(minLength: 0)
        Text(minutes.map { "\($0) min" } ?? "Not set").foregroundStyle(palette.textSecondary)
        HStack {
          SheetStepButton(
            symbol: "minus", label: "Decrease duration", size: Pebble.Size.SheetRow.stepButton,
            disabled: (minutes ?? 0) <= 1
          ) { minutes = max(1, (minutes ?? 1) - 1) }
          .accessibilityIdentifier("decreaseDuration")
          SheetStepButton(
            symbol: "plus", label: "Increase duration", size: Pebble.Size.SheetRow.stepButton,
            disabled: (minutes ?? 0) >= 90
          ) { minutes = min(90, (minutes ?? 9) + 1) }
          .accessibilityIdentifier("increaseDuration")
        }
      }
      row {
        Text("Ended").font(Pebble.TypeStyle.rowTitle)
        Spacer(minLength: 0)
        if picking {
          let now = Date()
          let range = Self.range(at: now)
          DatePicker(
            "Ended",
            selection: Binding {
              max(range.lowerBound, min(ended ?? now, now))
            } set: { choice in
              let time = calendar.dateComponents([.hour, .minute], from: choice)
              let date = calendar.nextDate(
                after: now.addingTimeInterval(1), matching: time,
                matchingPolicy: .nextTime, direction: .backward)
              if let date, range.contains(date) { ended = date }
            }, in: range, displayedComponents: .hourAndMinute
          )
          .datePickerStyle(.wheel)
          .labelsHidden()
          .accessibilityLabel("Ended")
        } else {
          Button {
            picking = true
          } label: {
            Text(ended?.formatted(date: .omitted, time: .shortened) ?? "Now")
              .padding(.horizontal, 16).frame(minHeight: 44)
          }
          .buttonStyle(PebbleButtonStyle())
          .accessibilityLabel("Ended")
          .accessibilityValue(ended?.formatted(date: .abbreviated, time: .shortened) ?? "Now")
        }
      }
    }
  }

  private func row<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    return layout { content() }
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.SheetRow.minHeight, alignment: .leading)
      .pebbleRecessed(radius: Pebble.Size.SheetRow.radius)
  }
}

private struct SheetPrimaryButton: View {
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

private struct LogSheet<Content: View, Actions: View>: View {
  let title: String
  let store: QuickLogStore
  let canCancel: Bool
  @ViewBuilder let content: () -> Content
  @ViewBuilder let actions: () -> Actions
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.pebblePalette) private var palette
  @Environment(\.pebbleMode) private var mode
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Group {
      if scenePhase == .active {
        NavigationStack {
          ScrollView {
            VStack(alignment: .leading, spacing: 18) { content() }
              .padding(.horizontal, Pebble.Spacing.screenMargin)
              .padding(.vertical, 12)
              .disabled(store.phase != .ready)
          }
          .scrollDismissesKeyboard(.interactively)
          .safeAreaInset(edge: .bottom, spacing: 0) {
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
            .padding(.top, 8)
            .padding(.bottom, Pebble.Size.SheetPrimary.aboveSafeArea)
            .background { sheetBackground }
          }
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
                .accessibilityLabel("Cancel")
                .disabled(store.phase == .working)
              }
            }
          }
        }
      } else {
        palette.background.ignoresSafeArea().accessibilityHidden(true)
      }
    }
    .overlay(alignment: .top) {
      if let edge = palette.sheetTopEdge { edge.frame(height: 1).allowsHitTesting(false) }
    }
    .presentationDetents([.large])
    .presentationDragIndicator(.visible)
    .presentationBackground(palette.sheetBackground)
    .interactiveDismissDisabled(store.phase == .working)
  }

  private var sheetBackground: some View {
    palette.sheetBackground.overlay {
      if mode == .light && contrast != .increased && !reduceTransparency {
        Image(decorative: "PebbleGrain").resizable(resizingMode: .tile)
      }
    }.ignoresSafeArea().accessibilityHidden(true)
  }
}
