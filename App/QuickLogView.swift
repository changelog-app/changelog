import Core
import SwiftUI

struct QuickLogView: View {
  let store: QuickLogStore
  let account: AccountHolder
  let hour: TimelineHour
  let radial: RadialInteraction
  let routing: MainScreenRouting
  let clearance: ListClearance
  @Environment(\.pebblePalette) private var palette
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var sheet: QuickLogSheet?
  @State private var edits = EntryEditHost()
  @State private var note = NoteDraft()
  @State private var restoreEstimateFocus = false
  @AccessibilityFocusState private var estimateCardFocused: Bool
  @State private var showCaregivers = false
  var estimatePresentation = EstimatePresentation()
  var drawerSettings = LogDrawerSettings()

  @State private var height: CGFloat = 0
  @State private var recentLine = RecentLineSpace()
  private var shortScreen: Bool { height > 0 && height < Self.shortHeight }

  var body: some View {
    let request = LogSheetRequest.shared
    let candidate = request.candidate(
      whenReady: scenePhase == .active && store.canOpen(request.sheet, account, over: sheet))
    TimelineScreen(
      store: store, hour: hour, routing: routing, clearance: clearance, sheet: $sheet,
      recentLine: $recentLine
    ) { header }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.height
    } action: {
      height = $0
    }
    // Without its slot nothing measures any more: the newest day gets its line back.
    .onChange(of: hasRecentLineSlot) { _, exists in
      if !exists { recentLine.measure(free: 0, room: nil) }
    }
    .navigationTitle(
      (6..<20).contains(Calendar.current.component(.hour, from: hour.start)) ? "Today" : "Tonight"
    )
    .navigationBarTitleDisplayMode(.inline)
    .id(store.eraseGeneration)
    .navigationDestination(isPresented: $showCaregivers) {
      if let flow = account.caregiverFlow { CaregiversScreen(flow: flow, store: store) }
    }
    .onChange(of: showCaregivers) { _, showing in if showing { store.leaveUndoTab() } }
    .onChange(of: routing.topRequests) { showCaregivers = false }
    .onChange(of: LogDrawerSettings.running(in: store.summary), initial: true) { _, running in
      drawerSettings.track(running)
    }
    .onChange(of: scenePhase) {
      if scenePhase == .background { radial.cancel() }
    }
    .onChange(of: store.eraseGeneration) {
      radial.cancel()
      LogSheetRequest.shared.pending = nil
      restoreEstimateFocus = false
      if case .settings = sheet { return }
      sheet = nil
    }
    .onChange(of: store.eraseGeneration, initial: true) { _, generation in
      note.forget(unless: generation)
    }
    .onChange(of: canShowEstimateDetails) {
      if !canShowEstimateDetails, case .estimateDetails = sheet { sheet = nil }
    }
    .onChange(of: sheet?.id) {
      edits.shows(sheet?.editing)
      if let sheet, case .estimateDetails = sheet { return }
      if sheet != nil { restoreEstimateFocus = false }
    }
    .task(id: candidate) {
      if await request.take(candidate) { showEntry(request.sheet == .pump ? .pump : .bottle) }
    }
    .modifier(
      MainToolbar(
        store: store, flow: account.caregiverFlow,
        openSettings: { sheet = .settings(focusEstimate: false) },
        openPicker: { sheet = .picker }, openCaregivers: { showCaregivers = true })
    )
    .routedLogSheet(item: $sheet, onDismiss: sheetDismissed, content: sheetContent)
  }

  /// On the smallest iPhone the last feed, diaper, estimate and four buttons just fit with tighter gaps.
  private static var shortHeight: CGFloat { 640 }

  /// The list's first row. At the largest sizes the log buttons come before the bands.
  @ViewBuilder private var header: some View {
    if typeSize.isAccessibilitySize {
      if !store.failures.isEmpty {
        VStack(spacing: 8) { FailedEntryBanners(store: store) }
          .padding(.horizontal, Pebble.Spacing.screenMargin)
          .padding(.bottom, Pebble.Spacing.sectionGapTimeline)
      }
      SyncRetryNotice(store: store, flow: account.caregiverFlow)
      actions
    } else {
      SyncRetryNotice(store: store, flow: account.caregiverFlow)
    }
    if let summary = store.summary {
      // The notice alone explains a log with only unreadable entries.
      if !store.entries.isEmpty || store.newerEntriesMessage == nil { cards(summary) }
      if summary.lastDiaper != nil {
        EachMinute(store: store) { now in
          if let diaper = diaperCopy(summary, now: now) { LastDiaperBand(copy: diaper) }
        }
        .padding(.top, Pebble.Spacing.sectionGapToday)
      }
      if hasRecentLineSlot { recentLineSlot(summary) }
      if summary.openNursing == nil {
        estimateBox(summary)
          .padding(.horizontal, Pebble.Spacing.readingInset)
          .padding(.top, estimateGap)
      }
    } else if store.phase != .unavailable {
      ProgressView("Opening journal").padding(.horizontal, Pebble.Spacing.readingInset)
    }
    if !typeSize.isAccessibilitySize {
      actions.padding(.top, buttonGap)
    }
    Color.clear.frame(height: Pebble.Spacing.bannerAboveButtons).accessibilityHidden(true)
  }

  private var estimateGap: CGFloat { shortScreen ? 4 : Pebble.Spacing.sectionGapToday }
  private var buttonGap: CGFloat { shortScreen ? 8 : Pebble.Spacing.bannerAboveButtons }

  private var hasRecentLineSlot: Bool { store.summary != nil && !typeSize.isAccessibilitySize }

  private func recentLineSlot(_ summary: Summary) -> some View {
    let unreadable = store.entries.isEmpty && store.newerEntriesMessage != nil
    return RecentLineSlot(
      store: store,
      line: unreadable
        ? nil
        : { now in
          RecentLine(
            entries: store.entries, running: summary.openNursing?.id,
            now: RecentLine.clock(tick: now, changed: store.estimateNow))
        },
      form: RecentLineForm(
        height: height, buttonRows: drawerSettings.value.rows().count, typeSize: typeSize),
      gap: summary.openNursing == nil ? estimateGap : buttonGap, space: $recentLine)
  }

  private func diaperCopy(_ summary: Summary, now: Date) -> LastDiaperBand.Copy? {
    LastDiaperBand.Copy(
      diaper: summary.lastDiaper, now: now,
      author: summary.lastDiaper.flatMap { RowSync($0.id, in: store)?.author })
  }

  private func cards(_ summary: Summary) -> some View {
    let animated = !reduceMotion
    let insertion: AnyTransition = animated ? .opacity.combined(with: .move(edge: .top)) : .identity
    return VStack(spacing: 0) {
      EachMinute(store: store) { now in
        FeedCard(
          store: store, summary: summary, now: now,
          switchSide: { startID, side in save(.nursingSwitch(startID: startID, side: side)) },
          editRunning: { id in
            if let entry = store.entries.first(where: { $0.id == id }) {
              sheet = .edit(entry, in: store)
            }
          }
        )
      }
      .id(summary.openNursing?.id)
      .transition(insertion)
    }
    .padding(Pebble.Spacing.readingInset)
    .background(palette.surfaceRecessed)
    .animation(
      animated ? .spring(response: 0.35, dampingFraction: 0.9) : nil,
      value: summary.openNursing?.id
    )
    .disabled(store.phase != .ready)
  }

  @ViewBuilder private var actions: some View {
    if store.summary != nil {
      QuickLogActions(store: store, preferences: drawerSettings.value, showEntry: showEntry)
        .disabled(store.phase != .ready)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("logTray")
        .padding(.horizontal, Pebble.Spacing.screenMargin)
        .padding(.bottom, typeSize.isAccessibilitySize ? Pebble.Spacing.sectionGapTimeline : 0)
    }
  }

  private func showEntry(_ kind: LogPicker.Kind) {
    sheet = kind == .bottle ? .bottle : .entry(kind)
  }

  private func save(_ kind: CareEvent.Kind) {
    Task { _ = await store.save(kind) }
  }
}

extension QuickLogView {
  fileprivate var canShowEstimateDetails: Bool {
    store.summary != nil && store.summary?.openNursing == nil && estimatePresentation.isEnabled
  }

  fileprivate func estimateBox(_ summary: Summary) -> some View {
    EachMinute(store: store) { now in
      EstimateBox(
        copy: estimatePresentation.copy(for: summary, now: now),
        cardFocused: $estimateCardFocused,
        openSettings: { sheet = .settings(focusEstimate: true) },
        openDetails: {
          estimateCardFocused = false
          restoreEstimateFocus = true
          sheet = .estimateDetails
        })
    }
  }

  fileprivate func sheetDismissed() {
    edits.dismissed(showing: sheet?.editing)
    if restoreEstimateFocus, canShowEstimateDetails { estimateCardFocused = true }
    restoreEstimateFocus = false
  }

  @ViewBuilder
  fileprivate func sheetContent(_ route: QuickLogSheet) -> some View {
    switch route {
    case .picker: LogPicker(store: store, select: showEntry)
    case .bottle: BottleEntrySheet(store: store)
    case .entry(let kind): LogDestination(store: store, kind: kind, note: note)
    case .edit(let session): EntryEditSheet(session: session)
    case .settings(let focus): SettingsView(store: store, account: account, focusEstimate: focus)
    case .estimateDetails:
      if let summary = store.summary, canShowEstimateDetails {
        EachMinute(store: store) { now in
          EstimateDetailsSheet(
            copy: estimatePresentation.copy(for: summary, now: now), store: store
          ) { sheet = .settings(focusEstimate: true) }
        }
        #if DEBUG && targetEnvironment(simulator)
          .modifier(QAEstimateEnvironment())
        #endif
      }
    }
  }
}
