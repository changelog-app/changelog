import Core
import SwiftUI

struct QuickLogView: View {
  let store: QuickLogStore
  let flow: CaregiverFlow?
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
  @State private var opensEstimateSettings = false
  var estimatePresentation = EstimatePresentation()
  var drawerSettings = LogDrawerSettings()

  /// Not the height of the list: that one changes when a feed starts or stops.
  @Environment(\.idlePageHeight) private var height
  @State private var recentLine = RecentLineSpace()
  private var shortScreen: Bool { height > 0 && height < Self.shortHeight }

  var body: some View {
    TimelineScreen(
      store: store, hour: hour, routing: routing, clearance: clearance, sheet: $sheet,
      recentLine: $recentLine
    ) { header }
    // Without its slot nothing measures any more: the newest day gets its line back.
    .onChange(of: hasRecentLineSlot) { _, exists in
      if !exists { recentLine.measure(free: 0, room: nil) }
    }
    .navigationTitle(hour.pageTitle)
    .navigationBarTitleDisplayMode(.inline)
    .id(store.eraseGeneration)
    .toolbarVisibility(.hidden, for: .navigationBar)
    .onChange(of: routing.addRequests) { if routing.page == .today { sheet = .picker } }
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
    .modifier(OpensRequestedDrawer(store: store, routing: routing, sheet: $sheet))
    .modifier(SharingSwitchAlert(flow: flow))
    .routedLogSheet(item: $sheet, onDismiss: sheetDismissed, content: sheetContent)
  }

  /// On the smaller iPhones the last feed, diaper, estimate and four buttons just fit with tighter gaps.
  private static var shortHeight: CGFloat { 690 }

  /// The list's first row. At the largest sizes the log buttons come before the bands.
  @ViewBuilder private var header: some View {
    if typeSize.isAccessibilitySize {
      SyncRetryNotice(store: store, flow: flow)
      actions
    } else {
      SyncRetryNotice(store: store, flow: flow)
    }
    if let summary = store.summary {
      if !store.entries.isEmpty {
        cards(summary)
      } else if store.newerEntriesMessage == nil {
        // Else the notice alone explains a log with only unreadable entries.
        EmptyLogPrompt()
      }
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
    RecentLineSlot(
      store: store,
      line: store.entries.isEmpty
        ? nil
        : { now in
          RecentLine(
            entries: store.entries, running: summary.openNursing?.id,
            now: RecentLine.clock(tick: now, changed: store.estimateNow))
        },
      form: RecentLineForm(
        height: height, buttonRows: drawerSettings.value.rows().count, typeSize: typeSize),
      gap: summary.openNursing == nil ? estimateGap : buttonGap,
      nursing: summary.openNursing != nil, space: $recentLine)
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
    .modifier(OffWhileSaving(store: store))
  }

  @ViewBuilder private var actions: some View {
    if store.summary != nil {
      QuickLogActions(store: store, preferences: drawerSettings.value, showEntry: showEntry)
        .modifier(OffWhileSaving(store: store))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("logTray")
        .onGeometryChange(for: CGRect.self) {
          $0.frame(in: .global)
        } action: {
          clearance.showLogButtons($0)
        }
        .onAppear { clearance.restoreLogButtons() }
        .onDisappear { clearance.hideLogButtons() }
        .padding(.horizontal, Pebble.Spacing.screenMargin)
        .padding(.bottom, typeSize.isAccessibilitySize ? Pebble.Spacing.sectionGapTimeline : 0)
    }
  }

  private func showEntry(_ kind: LogPicker.Kind) {
    if sheet == nil { AppReports.shared.begin(.drawerOpen) }
    sheet = .log(kind, over: sheet, in: store)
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
        openSettings: { routing.open(.estimate) },
        openDetails: {
          estimateCardFocused = false
          restoreEstimateFocus = true
          sheet = .estimateDetails
        })
    }
  }

  fileprivate func sheetDismissed() {
    edits.dismissed(showing: sheet?.editing)
    if opensEstimateSettings {
      opensEstimateSettings = false
      restoreEstimateFocus = false
      routing.open(.estimate)
    }
    if restoreEstimateFocus, canShowEstimateDetails { estimateCardFocused = true }
    restoreEstimateFocus = false
  }

  @ViewBuilder
  fileprivate func sheetContent(_ route: QuickLogSheet) -> some View {
    switch route {
    case .picker: LogPicker(store: store, select: showEntry)
    case .log(let draft): LogDestination(store: store, draft: draft, note: note)
    case .edit(let session): EntryEditSheet(session: session)
    case .estimateDetails:
      if let summary = store.summary, canShowEstimateDetails {
        EachMinute(store: store) { now in
          EstimateDetailsSheet(
            copy: estimatePresentation.copy(for: summary, now: now), store: store
          ) {
            opensEstimateSettings = true
            sheet = nil
          }
        }
        #if DEBUG && targetEnvironment(simulator)
          .modifier(QAEstimateEnvironment())
        #endif
      }
    }
  }
}

/// The root is drawn again for each new entry. Without this the page would be drawn again with it: its settings never
/// compare as equal.
extension QuickLogView: Equatable {
  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.store === rhs.store && lhs.flow === rhs.flow && lhs.hour == rhs.hour
      && lhs.radial === rhs.radial && lhs.routing === rhs.routing
      && lhs.clearance === rhs.clearance
  }
}

/// Opens the drawer a widget or Siri asked for. Reads the store by itself: a save doesn't draw the page again.
private struct OpensRequestedDrawer: ViewModifier {
  let store: QuickLogStore
  let routing: MainScreenRouting
  @Binding var sheet: QuickLogSheet?
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    let request = LogSheetRequest.shared
    let candidate = request.candidate(
      whenReady: scenePhase == .active && store.canOpen(request.sheet, routing, over: sheet))
    content.task(id: candidate) {
      guard candidate != nil, await noSheetInTheWay() else { return }
      if await request.take(candidate) {
        sheet = .log(request.sheet == .pump ? .pump : .bottle, over: sheet, in: store)
      }
    }
  }

  /// A sheet of Trends or Settings outlives the switch to Today. The request waits until it is gone.
  private func noSheetInTheWay() async -> Bool {
    while sheet == nil, UIApplication.shared.presentsSheet {
      guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return false }
    }
    return true
  }
}
