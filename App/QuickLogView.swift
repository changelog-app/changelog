import Core
import SwiftUI

struct QuickLogView: View {
  let store: QuickLogStore
  let account: AccountHolder
  let now: Date
  let radial: RadialInteraction
  @Environment(\.pebblePalette) private var palette
  @Environment(\.scenePhase) private var systemScenePhase
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .subheadline) private var bannerSlotHeight = Pebble.Size.bannerMinHeight
  @State private var sheet: QuickLogSheet?
  @State private var restoreEstimateFocus = false
  @AccessibilityFocusState private var estimateCardFocused: Bool
  @State private var showCaregivers = false
  var estimatePresentation = EstimatePresentation()
  var drawerSettings = LogDrawerSettings()

  #if DEBUG && targetEnvironment(simulator)
    @State private var qaEstimateInactive = false
  #endif

  var body: some View {
    let request = BottleSheetRequest.shared
    let candidate = request.candidate(
      whenReady: scenePhase == .active && store.canOpenBottleSheet(account, sheet))
    ZStack {
      if scenePhase == .active {
        journalContent
          .navigationTitle(
            (6..<20).contains(Calendar.current.component(.hour, from: now)) ? "Today" : "Tonight"
          )
          .navigationBarTitleDisplayMode(.inline)
      } else {
        palette.background.ignoresSafeArea().accessibilityHidden(true)
          .toolbar(.hidden, for: .navigationBar)
      }
    }
    .id(store.eraseGeneration)
    .navigationDestination(isPresented: $showCaregivers) {
      if let flow = account.caregiverFlow { CaregiversScreen(flow: flow, store: store) }
    }
    .onChange(of: LogDrawerSettings.running(in: store.summary), initial: true) { _, running in
      drawerSettings.track(running)
    }
    .onChange(of: store.eraseGeneration) {
      radial.cancel()
      BottleSheetRequest.shared.pending = nil
      restoreEstimateFocus = false
      if case .settings = sheet { return }
      sheet = nil
    }
    .onChange(of: canShowEstimateDetails) {
      if !canShowEstimateDetails, case .estimateDetails = sheet { sheet = nil }
    }
    .onChange(of: sheet?.id) {
      if let sheet, case .estimateDetails = sheet { return }
      if sheet != nil { restoreEstimateFocus = false }
    }
    .task(id: candidate) {
      if await request.take(candidate) { sheet = .bottle }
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
    .routedLogSheet(item: $sheet, onDismiss: sheetDismissed, content: sheetContent)
    #if DEBUG && targetEnvironment(simulator)
      .environment(\.scenePhase, scenePhase)
      .task {
        for await inactive in QAHooks.estimatePrivacyRequests() { qaEstimateInactive = inactive }
      }
    #endif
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
    .radialHost(radial)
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
    ScrollViewReader { scroll in
      ScrollView { journalRows }
        .revealNewestFailure(store, using: scroll)
    }
  }

  private var journalRows: some View {
    VStack(alignment: .leading, spacing: Pebble.Spacing.readingInset) {
      if typeSize.isAccessibilitySize {
        FailedEntryBanners(store: store).padding(.horizontal, Pebble.Spacing.screenMargin)
      }
      JournalSyncNotice(
        store: store, flow: account.caregiverFlow, showCaregivers: $showCaregivers)
      if typeSize.isAccessibilitySize {
        actions.padding(.horizontal, Pebble.Spacing.screenMargin)
      }
      if let summary = store.summary {
        cards(summary)
      } else if store.phase != .unavailable {
        ProgressView("Opening journal").padding(.horizontal, Pebble.Spacing.readingInset)
      }
      if !typeSize.isAccessibilitySize {
        FailedEntryBanners(store: store).padding(.horizontal, Pebble.Spacing.screenMargin)
      }
      if let summary = store.summary {
        RecordTray(store: store, summary: summary, now: now) { entry in
          if let target = store.pumpAmountTarget(for: entry.id) {
            sheet = .addAmount(target, entry)
          }
        }
        .padding(.horizontal, Pebble.Spacing.readingInset)
        .disabled(store.phase != .ready)
        estimateBox(summary).padding(.horizontal, Pebble.Spacing.readingInset)
      }
    }
    .padding(.top, 8)
    .padding(.bottom, typeSize.isAccessibilitySize ? Pebble.Spacing.readingInset : 0)
  }

  private func cards(_ summary: Summary) -> some View {
    let animated = !reduceMotion
    let insertion: AnyTransition = animated ? .opacity.combined(with: .move(edge: .top)) : .identity
    return VStack(spacing: Pebble.Spacing.readingInset) {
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
    .padding(Pebble.Spacing.readingInset)
    .background(palette.surfaceRecessed)
    .animation(
      animated ? .spring(response: 0.35, dampingFraction: 0.9) : nil,
      value: [summary.openNursing?.id, summary.openPump?.id]
    )
    .disabled(store.phase != .ready)
  }

  private var actions: some View {
    VStack(spacing: Pebble.Spacing.bannerAboveButtons) {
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
          store: store, preferences: drawerSettings.value, showEntry: showEntry,
          showPastPump: { sheet = .pastPump }
        )
        .disabled(store.phase != .ready)
      }
    }
  }

  private var feedback: some View {
    ZStack {
      if case .saved(let event) = store.banner, let minutes = store.radialMinutes(for: event.id) {
        RadialSavedBanner(receipt: RadialReceipt(event: event, minutes: minutes), store: store) {
          sheet = .edit($0)
        }
      } else if let banner = store.banner {
        QuickLogBanner(
          banner: banner, phase: store.phase,
          undoStop: undoNursingStop
        ) {
          Task { await store.refresh() }
        }
        .transition(reduceMotion ? .identity : .opacity)
      }
    }
    .animation(
      reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.9),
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

extension QuickLogView {
  fileprivate var scenePhase: ScenePhase {
    #if DEBUG && targetEnvironment(simulator)
      if qaEstimateInactive { return .inactive }
    #endif
    return systemScenePhase
  }

  fileprivate var canShowEstimateDetails: Bool {
    store.summary != nil && store.summary?.openNursing == nil && estimatePresentation.isEnabled
  }

  fileprivate func estimateBox(_ summary: Summary) -> some View {
    EstimateBox(
      copy: estimatePresentation.copy(for: summary, now: store.estimateNow),
      cardFocused: $estimateCardFocused,
      openSettings: { sheet = .settings(focusEstimate: true) },
      openDetails: {
        estimateCardFocused = false
        restoreEstimateFocus = true
        sheet = .estimateDetails
      })
  }

  fileprivate func sheetDismissed() {
    if restoreEstimateFocus, canShowEstimateDetails { estimateCardFocused = true }
    restoreEstimateFocus = false
  }

  @ViewBuilder
  fileprivate func sheetContent(_ route: QuickLogSheet) -> some View {
    switch route {
    case .picker: LogPicker(store: store, select: showEntry)
    case .bottle: BottleEntrySheet(store: store)
    case .entry(let kind): LogDestination(store: store, kind: kind)
    case .pastPump: PumpEntrySheet(mode: .past, store: store)
    case .addAmount(let target, let entry):
      PumpEntrySheet(mode: .addAmount(targetID: target, entry: entry), store: store)
    case .edit(let entry): EntryEditor(store: store, entry: entry)
    case .settings(let focus): SettingsView(store: store, account: account, focusEstimate: focus)
    case .estimateDetails:
      if let summary = store.summary, canShowEstimateDetails {
        EstimateDetailsSheet(
          copy: estimatePresentation.copy(for: summary, now: store.estimateNow), store: store
        ) { sheet = .settings(focusEstimate: true) }
      }
    }
  }
}
