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
          amount: $amount, unit: $unit, validation: validation, caption: caption,
          fieldID: "bottleAmount", editing: $editingAmount,
          clearBottleDefaults: {
            amount = ""
            milk = nil
          })
        LogTimeStepper(store: store, field: .when, selection: $selection)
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
      amount = SheetVolume.startingText(last, in: unit, locale: locale)
      previousAmount = amount.isEmpty ? nil : last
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
    case log
    case addAmount(targetID: UUID, entry: TimelineEntry)
  }

  var mode = Mode.log
  let store: QuickLogStore
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.locale) private var locale
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dismiss) private var dismiss
  @State private var initialized = false
  @State private var amount = ""
  @State private var minutes: Int?
  @State private var endTime = LogTimeSelection.now
  @State private var editingAmount = false

  var body: some View {
    LogSheet(title: "Pump", store: store, canCancel: true) {
      if case .addAmount(_, let entry) = mode, case .pump(let end, _, _) = entry.value {
        Text("Ended \(end.formatted(date: .abbreviated, time: .shortened))")
          .font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
      }
      AmountControl(
        amount: $amount, unit: $unit, validation: validation,
        caption: logs ? "Total from both sides." : nil, fieldID: "pumpAmount",
        editing: $editingAmount)
      if logs {
        LogTimeStepper.LogDurationControl(minutes: $minutes)
        LogTimeStepper(
          store: store, field: .ended, selection: $endTime, duration: minutes, issue: timeIssue)
      }
    } actions: {
      TimelineView(.everyMinute) { _ in
        let now = LogSheetClock.shown(store)
        SheetPrimaryButton(
          title: logs ? "Log pump" : "Add amount", id: logs ? "savePump" : "addPumpAmount",
          enabled: store.phase == .ready
            && ((logs && validation == .empty) || validation.volume != nil)
            && (!logs || timeIssue(endTime.date(at: now), now, nil) == nil)
        ) { submit() }
      }
    }
    .onChange(of: store.phase, initial: true) {
      guard !initialized, store.phase == .ready else { return }
      amount = SheetVolume.startingText(
        store.summary?.lastPumpAmount, in: unit, locale: locale, typed: amount)
      initialized = true
    }
  }

  private var logs: Bool { if case .log = mode { true } else { false } }
  private var duration: TimeInterval? { minutes.map { TimeInterval($0 * 60) } }

  private func timeIssue(_ date: Date, _ now: Date, _ through: Date?) -> String? {
    let entry = Entry.pump(end: date, amount: validation.volume, duration: duration)
    return store.logSessionIssue(for: entry, through: through, now: now)?.logSheetMessage
  }

  private var validation: SheetVolume.Validation {
    SheetVolume.parse(amount, unit: unit, locale: locale)
  }

  private func submit() {
    let volume = validation.volume
    switch mode {
    case .log:
      let now = LogSheetClock.now
      let date = endTime.date(at: now)
      guard timeIssue(date, now, nil) == nil else { return }
      save(.pump(amount: volume, duration: duration), at: date)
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

extension EnvironmentValues {
  /// Scrolls the content of a `LogSheet`.
  @Entry var sheetScroll: ScrollViewProxy?
}

struct LogSheet<Content: View, Actions: View>: View {
  let title: String
  let store: QuickLogStore
  let canCancel: Bool
  var cancelLabel: LocalizedStringKey = "Cancel"
  @ViewBuilder let content: () -> Content
  @ViewBuilder let actions: () -> Actions
  @Environment(\.pebblePalette) private var palette
  @Environment(\.pebbleMode) private var mode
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
    NavigationStack {
      VStack(spacing: 0) {
        ScrollViewReader { scroll in
          ScrollView {
            VStack(alignment: .leading, spacing: 24) { content() }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, Pebble.Spacing.readingInset)
              .padding(.top, 12)
              .disabled(store.phase != .ready)
              .environment(\.sheetScroll, scroll)
              .onGeometryChange(
                for: CGFloat.self, of: { $0.size.height }, action: { contentHeight = $0 })
          }
          .frame(maxHeight: fits ? contentHeight : .infinity)
          .scrollDismissesKeyboard(.interactively)
        }
        if Actions.self != EmptyView.self {
          footer
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(
              for: CGFloat.self, of: { $0.size.height }, action: { footerHeight = $0 })
        }
      }
      .padding(.bottom, Size.bottomAboveSafeArea)
      .frame(maxHeight: .infinity, alignment: .top)
      .background(palette.sheetBackground)
      .foregroundStyle(palette.textPrimary)
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if canCancel {
          ToolbarItem(placement: .cancellationAction) {
            Button(action: dismiss.callAsFunction) {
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
      }
    )
    .presentationDetents(fits ? [.height(requestedHeight)] : [.large])
    .presentationDragIndicator(.visible)
    .presentationBackground(palette.sheetBackground)
    .interactiveDismissDisabled(store.phase == .working)
    .animation(sheetAnimation, value: fits ? requestedHeight : nil)
  }

  private var sheetAnimation: Animation? {
    reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.9)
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
}
