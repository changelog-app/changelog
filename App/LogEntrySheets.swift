import Core
import SwiftUI

struct BottleEntrySheet: View {
  let store: QuickLogStore
  var practice: RadialPractice?
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.dismiss) private var dismiss
  @State private var initialized = false
  @State private var amount = AmountDraft(unit: .milliliters)
  @State private var milk: MilkType?
  @State private var selection = LogTimeSelection.now

  var body: some View {
    LogSheet(title: "Bottle", store: store, canCancel: true) {
      if initialized {
        MilkTypeControl(milk: $milk)
        AmountControl(amount: $amount, fieldID: "bottleAmount")
        LogTimeStepper(store: store, field: .when, selection: $selection)
      } else if store.phase != .unavailable {
        ProgressView("Opening journal")
      }
    } actions: {
      SheetPrimaryButton(
        title: "Log bottle", id: "saveBottle",
        enabled: initialized && store.phase == .ready && amount.validation.hint == nil
      ) {
        let id = UUID()
        let date = selection.date(at: LogSheetClock.now)
        let volume = amount.validation.volume
        let milk = milk
        endTyping()
        if let practice {
          practice.chose(CareEvent(date: date, kind: .bottle(amount: volume, milk: milk)))
          return dismiss()
        }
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
      if practice == nil { await store.refresh() }
      loadDraftIfReady()
    }
    .onChange(of: store.phase) { loadDraftIfReady() }
    .onChange(of: amount.unit) { if practice == nil { unit = amount.unit } }
  }

  private func loadDraftIfReady() {
    guard !initialized, store.phase == .ready else { return }
    var last: Volume?
    if case .bottle(let amount, _) = store.summary?.lastBottle?.kind { last = amount }
    amount = AmountDraft(last: last, unit: practice?.unit ?? unit)
    milk = store.lastMilkType
    initialized = true
  }
}

struct PumpEntrySheet: View {
  let store: QuickLogStore
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.dismiss) private var dismiss
  @State private var initialized = false
  @State private var amount = AmountDraft(unit: SettingsPreferences().volumeUnit)
  @State private var minutes: Int?
  @State private var endTime = LogTimeSelection.now

  var body: some View {
    LogSheet(title: "Pump", store: store, canCancel: true) {
      AmountControl(amount: $amount, fieldID: "pumpAmount")
      LogTimeStepper.LogDurationControl(minutes: $minutes)
      LogTimeStepper(
        store: store, field: .ended, selection: $endTime, duration: minutes, issue: timeIssue)
    } actions: {
      TimelineView(.everyMinute) { _ in
        let now = LogSheetClock.shown(store)
        SheetPrimaryButton(
          title: "Log pump", id: "savePump",
          enabled: store.phase == .ready && amount.validation.hint == nil
            && timeIssue(endTime.date(at: now), now, nil) == nil
        ) { submit() }
      }
    }
    .onChange(of: store.phase, initial: true) {
      guard !initialized, store.phase == .ready else { return }
      amount = AmountDraft(last: store.summary?.lastPumpAmount, unit: unit)
      initialized = true
    }
    .onChange(of: amount.unit) { unit = amount.unit }
  }

  private var duration: TimeInterval? { minutes.map { TimeInterval($0 * 60) } }

  private func timeIssue(_ date: Date, _ now: Date, _ through: Date?) -> String? {
    let entry = Entry.pump(end: date, amount: amount.validation.volume, duration: duration)
    return store.logSessionIssue(for: entry, through: through, now: now)?.logSheetMessage
  }

  private func submit() {
    let now = LogSheetClock.now
    let date = endTime.date(at: now)
    guard timeIssue(date, now, nil) == nil else { return }
    save(.pump(amount: amount.validation.volume, duration: duration), at: date)
    endTyping()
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
  /// Counts taps on an empty place in a `LogSheet`: each one closes an open wheel or calendar.
  @Entry var sheetEmptyTaps = 0
}

struct LogSheet<Content: View, Actions: View>: View {
  let title: String
  let store: QuickLogStore
  let canCancel: Bool
  var cancelLabel: LocalizedStringKey = "Cancel"
  /// Editing: closing saves, also while the store is busy. An older refusal says nothing about this drawer.
  var savesOnClose = false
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
  @State private var emptyTaps = 0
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
              .environment(\.sheetEmptyTaps, emptyTaps)
              .background { emptySpace }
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
      .background { emptySpace }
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
    .interactiveDismissDisabled(!savesOnClose && store.phase == .working)
    .accessibilityAction(.escape) {
      if savesOnClose || store.phase != .working { dismiss() }
    }
    .animation(sheetAnimation, value: fits ? requestedHeight : nil)
  }

  /// Behind the controls: a tap on one of them, or in a picker, never gets here.
  private var emptySpace: some View {
    palette.sheetBackground.gesture(
      TapWatch {
        endTyping()
        emptyTaps += 1
      })
  }

  private var sheetAnimation: Animation? {
    reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.9)
  }

  private var footer: some View {
    VStack(spacing: 4) {
      if let banner = store.banner {
        switch banner {
        case .rejected where savesOnClose: EmptyView()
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
