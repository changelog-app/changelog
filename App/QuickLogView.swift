import Core
import SwiftUI

struct QuickLogView: View {
  let store: QuickLogStore
  let account: AccountHolder
  let now: Date
  @Environment(\.pebblePalette) private var palette
  @Environment(\.pebbleMode) private var mode
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("nextFeedIntervalMinutes") private var intervalMinutes = 0
  @ScaledMetric(relativeTo: .subheadline) private var bannerSlotHeight = Pebble.Size.bannerMinHeight
  @State private var sheet: QuickLogSheet?

  var body: some View {
    Group {
      if scenePhase == .active {
        journalContent
          .navigationTitle(
            (6..<20).contains(Calendar.current.component(.hour, from: now)) ? "Today" : "Tonight"
          )
          .navigationBarTitleDisplayMode(.inline)
      } else {
        privacyCover.toolbar(.hidden, for: .navigationBar)
      }
    }
    .id(store.eraseGeneration)
    .onChange(of: store.eraseGeneration) {
      BottleSheetRequest.shared.pending = false
      if case .settings = sheet { return }
      sheet = nil
    }
    .onChange(
      of: scenePhase == .active && BottleSheetRequest.shared.canOpen(store, account, sheet),
      initial: true
    ) { _, ready in
      guard ready else { return }
      BottleSheetRequest.shared.pending = false
      sheet = .bottle
    }
    .toolbar {
      if scenePhase == .active {
        ToolbarItem(placement: .topBarLeading) {
          Button {
            sheet = .settings(focusEstimate: false)
          } label: {
            Label("Settings", systemImage: "gearshape")
              .labelStyle(.iconOnly)
          }
          .accessibilityIdentifier("settings")
          .accessibilityShowsLargeContentViewer { Label("Settings", systemImage: "gearshape") }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            sheet = .picker
          } label: {
            Label("Log", systemImage: "plus")
              .labelStyle(.iconOnly)
              .frame(width: Pebble.Size.navButton, height: Pebble.Size.navButton)
          }
          .accessibilityLabel("Log")
          .accessibilityHint("Choose what to log")
          .accessibilityIdentifier("logAnything")
          .accessibilityShowsLargeContentViewer { Label("Log", systemImage: "plus") }
          .disabled(store.phase != .ready)
        }
      }
    }
    .routedLogSheet(item: $sheet) { sheet in
      switch sheet {
      case .picker: LogPicker(store: store, select: showEntry)
      case .bottle: BottleEntrySheet(store: store)
      case .entry(let kind): LogDestination(store: store, kind: kind)
      case .pastPump: PumpEntrySheet(mode: .past, store: store)
      case .addAmount(let target, let entry):
        PumpEntrySheet(mode: .addAmount(targetID: target, entry: entry), store: store)
      case .settings(let focus): SettingsView(store: store, account: account, focusEstimate: focus)
      }
    }
  }

  private var privacyCover: some View {
    palette.background.ignoresSafeArea().accessibilityHidden(true)
  }

  private var journalContent: some View {
    Group {
      if typeSize.isAccessibilitySize {
        VStack(spacing: 0) {
          let summary = store.summary
          journalScroll.clipped()
          if summary?.openNursing != nil || summary?.openPump != nil {
            RunningFeedAccessory(store: store, includesSwitch: true)
              .pinnedFeedTray()
          }
        }
      } else {
        journalScroll
          .safeAreaInset(edge: .bottom, spacing: Pebble.Spacing.sectionGapToday) { dock }
          .scrollEdgeEffectStyle(.soft, for: .bottom)
      }
    }
    .foregroundStyle(palette.textPrimary)
  }

  private var dock: some View {
    actions
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.bottom, Pebble.Size.LogButtonGrid.aboveTabBar)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("logTray")
  }

  private var journalScroll: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapToday) {
        if typeSize.isAccessibilitySize { actions }
        if let summary = store.summary {
          cards(summary)
        } else if store.phase != .unavailable {
          ProgressView("Opening journal")
        }
        FailedEntryBanners(store: store)
        if let summary = store.summary {
          RecordTray(store: store, summary: summary, now: now) { entry in
            if let target = store.pumpAmountTarget(for: entry.id) {
              sheet = .addAmount(target, entry)
            }
          }
          .disabled(store.phase != .ready)
          EstimateBox(
            estimate: summary.nextFeedEstimate(intervalMinutes: intervalMinutes),
            intervalMinutes: intervalMinutes
          ) {
            sheet = .settings(focusEstimate: true)
          }
        }
      }
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.top, Pebble.Spacing.sectionGapToday)
      .padding(.bottom, typeSize.isAccessibilitySize ? Pebble.Spacing.sectionGapToday : 0)
    }
  }

  private func cards(_ summary: Summary) -> some View {
    let animated = !mode.isStill(reduceMotion: reduceMotion)
    let insertion: AnyTransition = animated ? .opacity.combined(with: .move(edge: .top)) : .identity
    return VStack(spacing: Pebble.Size.runningCardGap) {
      if summary.openNursing != nil || summary.openPump == nil {
        FeedCard(store: store, summary: summary, now: now) { startID, side in
          save(.nursingSwitch(startID: startID, side: side))
        }
        .id(summary.openNursing?.id)
        .transition(insertion)
      }
      if let pump = summary.openPump {
        FeedCard(store: store, summary: summary, now: now, pumping: true) { _, _ in }
          .id(pump.id)
          .transition(insertion)
      }
    }
    .animation(
      animated ? .spring(response: 0.35, dampingFraction: 0.9) : nil,
      value: [summary.openNursing?.id, summary.openPump?.id]
    )
    .disabled(store.phase != .ready)
  }

  private var actions: some View {
    VStack(spacing: Pebble.Spacing.bannerAboveButtons) {
      if store.aggregateSyncStatus == .failed {
        SyncSummaryLine(store: store)
      }
      if !typeSize.isAccessibilitySize, store.summary != nil {
        ZStack {
          Color.clear
            .frame(height: max(Pebble.Size.bannerMinHeight, bannerSlotHeight))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
          feedback
        }
      } else if store.banner != nil {
        feedback
      }
      if store.summary != nil {
        QuickLogActions(
          store: store, showEntry: showEntry, showPastPump: { sheet = .pastPump }
        )
        .disabled(store.phase != .ready)
      }
    }
  }

  private var feedback: some View {
    ZStack {
      if let banner = store.banner {
        QuickLogBanner(
          banner: banner, phase: store.phase,
          savedStatus: store.resultID.flatMap { store.syncStatus(for: $0) },
          undoStop: undoNursingStop
        ) {
          Task { await store.refresh() }
        }
        .transition(mode.isStill(reduceMotion: reduceMotion) ? .identity : .opacity)
      }
    }
    .animation(
      mode.isStill(reduceMotion: reduceMotion) ? nil : .spring(response: 0.4, dampingFraction: 0.9),
      value: store.banner != nil)
  }

  private var undoNursingStop: (() -> Void)? {
    guard case .saved(let event) = store.banner, case .nursingStop = event.kind else { return nil }
    return { save(.stopUndone(stopID: event.id)) }
  }

  private func showEntry(_ kind: LogPicker.Kind) {
    sheet = kind == .bottle ? .bottle : .entry(kind)
  }

  private func save(_ kind: CareEvent.Kind) {
    Task { _ = await store.save(kind) }
  }
}

extension CareEvent {
  var failedTitle: String {
    if case .stopUndone = kind { return "Couldn't resume the session" }
    return "Couldn't save \(failureSubject)"
  }

  fileprivate var failureSubject: String {
    switch kind {
    case .bottle: "the bottle"
    case .diaper: "the diaper"
    case .growth: "the measurement"
    case .note: "the note"
    case .nursingStart, .nursingSwitch, .nursingStop: "the feed"
    case .pumpStart, .pumpStop, .pumpAmount, .pump: "the pump"
    case .stopUndone, .correction: "your change"
    }
  }

  fileprivate func failureDetail(in unit: VolumeUnit) -> String {
    let operation =
      switch kind {
      case .bottle(let amount, let milk):
        Entry.bottle(date: date, amount: amount, milk: milk).logTitle(in: unit, spoken: true)
      case .diaper(let kind): "\(kind.rawValue.capitalized) diaper"
      case .growth: "Measurement"
      case .note: "Note"
      case .nursingStart(let side): side.map { "Start nursing, \($0.rawValue)" } ?? "Start nursing"
      case .nursingSwitch(_, let side): "Switch to \(side.rawValue)"
      case .nursingStop, .pumpStop: "Stop \(failureSubject)"
      case .pumpStart: "Start pumping"
      case .pumpAmount(_, let amount): "Add \(amount.formattedValue(in: unit)) \(unit.displayName)"
      case .pump(let amount, let duration):
        Entry.pump(end: date, amount: amount, duration: duration).logTitle(in: unit, spoken: true)
      case .stopUndone: "Resume session"
      case .correction(_, .note, _): "Edit note"
      case .correction(_, let replacement, _):
        replacement.map { "Edit: \($0.logTitle(in: unit, spoken: true))" } ?? "Remove entry"
      }
    return "\(operation), \(date.formatted(date: .abbreviated, time: .shortened))"
  }
}

struct FailedEntryBanners: View {
  let store: QuickLogStore

  var body: some View {
    ForEach(store.failures.reversed()) { event in
      QuickLogBanner(
        banner: .failed(event), phase: store.phase,
        discard: { Task { await store.discard(event.id) } },
        retry: { Task { _ = await store.retry(event.id) } })
    }
  }
}

struct QuickLogBanner: View {
  let banner: QuickLogStore.Banner
  let phase: QuickLogStore.Phase
  var savedStatus: SyncStatus?
  var undoStop: (() -> Void)?
  var discard: (() -> Void)?
  let retry: () -> Void
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    if case .saved(let event) = banner, case .stopUndone = event.kind {
      EmptyView()
    } else {
      bannerContent
    }
  }

  private var bannerContent: some View {
    Group {
      switch banner {
      case .saved(let event):
        let layout =
          savedStatus != nil && typeSize.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
          HStack {
            Image(systemName: savedStatus?.symbol ?? "checkmark.circle").accessibilityHidden(true)
            VStack(alignment: .leading) {
              Text(event.savedTitle)
                .font(Pebble.TypeStyle.bannerTitle)
                .accessibilityIdentifier("savedBanner")
              if let savedStatus {
                Text(savedStatus.bannerText)
                  .font(Pebble.TypeStyle.bannerSubtitle)
                  .foregroundStyle(palette.textSecondary)
              }
            }
          }
          if case .nursingStop = event.kind, let undoStop {
            Spacer(minLength: 0)
            Button(action: undoStop) {
              Label("Undo", systemImage: "arrow.uturn.backward")
                .font(Pebble.TypeStyle.pillLabel)
                .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
                .frame(minHeight: Pebble.Size.pillHeight)
            }
            .buttonStyle(PebbleButtonStyle())
            .disabled(phase != .ready)
            .accessibilityIdentifier("undoStop")
          }
        }
      case .failed(let event):
        let detail = event.failureDetail(in: unit)
        VStack(alignment: .leading) {
          warning(title: event.failedTitle, detail: "\(detail). Your entry is kept on this screen.")
          actionLayout {
            retryButton("Retry")
              .accessibilityLabel("Retry saving \(event.failureSubject)")
              .accessibilityValue(detail)
            if let discard {
              Button(action: discard) {
                Text("Discard").font(Pebble.TypeStyle.pillLabel)
                  .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
                  .frame(minHeight: Pebble.Size.minTapTarget)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .foregroundStyle(palette.textSecondary)
              .accessibilityLabel("Discard \(event.failureSubject)")
              .accessibilityValue(detail)
            }
          }
          .disabled(phase == .working)
        }
      case .alreadySaved:
        Text("Already saved. You can remove this entry in Timeline.").font(
          Pebble.TypeStyle.bannerTitle)
      case .rejected(let reason):
        Label("Change not saved. \(reason)", systemImage: "exclamationmark.circle")
          .font(Pebble.TypeStyle.bannerTitle)
      case .staleStop(let message):
        Text(message).font(Pebble.TypeStyle.bannerTitle)
      case .alreadyStopped(let author, let date):
        Text(alreadyStoppedMessage(by: author, at: date))
          .font(Pebble.TypeStyle.bannerTitle)
          .accessibilityIdentifier("alreadyStoppedBanner")
      case .unreadable:
        actionLayout {
          warning(title: "Can't read your journal", detail: "Reload it to keep logging.")
          retryButton("Reload journal")
            .disabled(phase == .working)
        }
      }
    }
    .padding(.leading, Pebble.Spacing.bannerPaddingLeading)
    .padding(.trailing, Pebble.Spacing.bannerPaddingTrailing)
    .padding(
      .vertical,
      undoStop != nil && !typeSize.isAccessibilitySize
        ? (Pebble.Size.bannerMinHeight - Pebble.Size.pillHeight) / 2
        : Pebble.Spacing.bannerPaddingVertical
    )
    .frame(maxWidth: .infinity, minHeight: Pebble.Size.bannerMinHeight, alignment: .leading)
    .pebbleRaised(radius: Pebble.Radius.banner)
  }

  private var actionLayout: AnyLayout {
    typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
  }

  private func warning(title: String, detail: String) -> some View {
    HStack {
      Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
      VStack(alignment: .leading) {
        Text(title).font(Pebble.TypeStyle.bannerTitle)
        Text(detail).font(Pebble.TypeStyle.bannerSubtitle).foregroundStyle(palette.textSecondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  private func retryButton(_ title: LocalizedStringKey) -> some View {
    Button(action: retry) {
      Label(title, systemImage: "arrow.counterclockwise")
        .font(Pebble.TypeStyle.pillLabel)
        .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
        .frame(minHeight: Pebble.Size.minTapTarget)
    }
    .buttonStyle(PebbleButtonStyle())
  }
}
