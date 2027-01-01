import Core
import SwiftUI
import UIKit

@main
struct ChangelogApp: App {
  @UIApplicationDelegateAdaptor(PracticePushDelegate.self) private var pushDelegate

  init() {
    // Before anything reads a session: a new start must not find an old one.
    #if DEBUG
      if !PracticeLaunch.requested { FirstRunProgress.shared.decide() }
    #else
      FirstRunProgress.shared.decide()
    #endif
    SnapshotPublisher.live.queue.async { CareWidgetFile.confirmation() }
    try? AccountJournalFiles.removeLegacyNursingFlag(in: AccountJournalFiles.appGroupDefaults)
    ShortcutEnvironment.resolveSharing = {
      let runtime = PracticePushRuntime.shared
      guard runtime.store.journal === CareJournal.shared, let flow = runtime.flow else {
        return nil
      }
      try? await flow.restoreForPush()
      runtime.store.live = runtime.live
      return runtime.store
    }
  }

  var body: some Scene {
    WindowGroup {
      #if DEBUG
        if PracticeLaunch.requested {
          PracticeLaunch()
        } else {
          LocalJournalRoot()
        }
      #else
        LocalJournalRoot()
      #endif
    }
  }
}

private struct LocalJournalRoot: View {
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    #if DEBUG && targetEnvironment(simulator)
      let requested = UserDefaults.standard.string(forKey: "qaWidgetAppearance")
      if QAHooks.enabled, let appearance = requested {
        QAWidgetFaces(appearance: appearance)
      } else {
        journal
      }
    #else
      journal
    #endif
  }

  private var journal: some View {
    PebbleRoot(runtime: .shared)
      #if DEBUG && targetEnvironment(simulator)
        .modifier(QASmallPhone())
      #endif
      .task(id: scenePhase) {
        guard scenePhase == .active else { return }
        SnapshotPublisher.live.clearConfirmation()
        await PracticePushRuntime.shared.selectForegroundWidget()
      }
  }
}

struct PebbleRoot: View {
  @State private var runtime: PracticePushRuntime
  private let firstRun = FirstRunProgress.shared
  var store: QuickLogStore { runtime.store }
  var caregiverFlow: CaregiverFlow? { runtime.flow }
  private var live: PracticeLiveSync { runtime.live }
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.scenePhase) var scenePhase
  @Environment(\.dynamicTypeSize) private var systemTypeSize
  @State var routing = MainScreenRouting()
  @State private var clearance = ListClearance()
  @State var messages = SavedMessages()
  @State private var pageTop = PageTop()
  @State var footerSpace = FooterSpace()
  @State private var radial = RadialInteraction()
  @State private var stopAccessibilityFocus = StopAccessibilityFocus()
  @State var account = AccountHolder()
  @State private var savedBanner = SavedBannerPresentation()
  @State var lastFailureAnnouncement: String?
  #if DEBUG && targetEnvironment(simulator)
    @State private var qaReply: String?
    @State private var qaPresentation = QAPresentationState()
  #endif

  init(runtime: PracticePushRuntime) {
    _runtime = State(initialValue: runtime)
  }

  var body: some View {
    #if DEBUG && targetEnvironment(simulator)
      Group {
        if QAHooks.testDynamicType {
          journal.dynamicTypeSize(qaPresentation.typeSize)
            .task {
              for await size in QAHooks.typeSizeRequests() { qaPresentation.typeSize = size }
            }
        } else {
          journal
        }
      }
      .environment(qaPresentation)
      .task { QAHooks.followAppearance() }
    #else
      journal
    #endif
  }

  var typeSize: DynamicTypeSize {
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.testDynamicType { return qaPresentation.typeSize }
    #endif
    return systemTypeSize
  }

  private var journal: some View {
    let openToday = NotificationCenter.default.publisher(for: OpenTodayForTimerIntent.notification)
    return TimelineView(EveryHour()) { context in
      let now = store.shownNow(tick: context.date)
      #if DEBUG && targetEnvironment(simulator)
        let hour = QAHooks.appearanceHour ?? Calendar.current.component(.hour, from: now)
      #else
        let hour = Calendar.current.component(.hour, from: now)
      #endif
      let preferredScheme = PebbleMode.preferredScheme(hour: hour)
      let mode: PebbleMode = (preferredScheme ?? colorScheme) == .dark ? .dark : .light
      let palette = Pebble.palette(for: mode)
      Group {
        if firstRun.isShown {
          FirstRunView(progress: firstRun, store: store, flow: caregiverFlow)
        } else {
          tabs(TimelineHour(containing: now, calendar: .current))
        }
      }
      .fontDesign(.rounded)
      .tint(palette.tabSelected)
      .environment(\.pebbleMode, mode)
      .environment(\.stopAccessibilityFocus, stopAccessibilityFocus)
      .environment(\.pebblePalette, palette)
      .environment(\.erasePhone, erasePhoneAction)
      .preferredColorScheme(preferredScheme)
    }
    #if DEBUG && targetEnvironment(simulator)
      .overlay(alignment: .topLeading) {
        if QAHooks.enabled { QAProbe(reply: qaReply, announcement: lastFailureAnnouncement) }
        if QAHooks.capturesTimer, let session = store.summary?.openNursing?.id {
          QATimerProbe(session: session)
        }
      }
    #endif
    .onChange(of: scenePhase) {
      if scenePhase == .active, firstRun.screen == .undecided { firstRun.decide() }
    }
    .onChange(of: firstRun.isShown) { _, shown in
      // A widget or Siri may have asked for a drawer meanwhile. That moment is gone.
      if shown { routing.startOver() } else { LogSheetRequest.shared.pending = nil }
    }
    .task(id: scenePhase) {
      guard scenePhase == .active else { return }
      #if DEBUG && targetEnvironment(simulator)
        if qaReply == nil { qaReply = await QAHooks.shortcutReply() }
      #endif
      await store.refreshEstimate()
    }
    .modifier(EstimateRefresh(store: store))
    .task { await BackupFiles.shared.cleanStaleExports() }
    .environment(live)
    .task(id: SyncClient.current.generation) {
      if account.service == nil {
        account.load(runtime: runtime)
        if caregiverFlow?.currentUser == nil { await caregiverFlow?.refresh() }
      }
      if let caregiverFlow {
        await live.observeAccounts(flow: caregiverFlow) {
          runtime.accountChanged()
          await runtime.reconcile(requestToken: false)
        }
      }
    }
    .task(id: scenePhase) {
      if scenePhase == .active { await runtime.restoreTimerObservers() }
    }
    .task(id: scenePhase == .active ? runtime.member : nil) {
      guard let caregiverFlow, let member = runtime.member else {
        await live.stop()
        return
      }
      guard scenePhase == .active else {
        live.leaveScreen()
        return
      }
      await store.restoreRealTimers(author: member.join)
      await live.start(flow: caregiverFlow, member: member)
    }
    .onChange(of: caregiverFlow?.liveMembership) { old, new in
      if old != nil || new != nil {
        Task { await runtime.membershipChanged(previous: old) }
      }
    }
    .task(id: scenePhase == .active ? caregiverFlow?.currentUser : nil) {
      guard scenePhase == .active, let caregiverFlow else { return }
      runtime.accountChanged()
      await caregiverFlow.refresh()
      guard !Task.isCancelled else { return }
      await runtime.reconcile(requestToken: true)
      guard caregiverFlow.currentUser != nil else { return }
      while !Task.isCancelled {
        do { try await Task.sleep(for: membershipInterval) } catch { return }
        await caregiverFlow.checkMembershipByTimer()
      }
    }
    .task(id: scenePhase == .active && caregiverFlow?.logReturn.accepted == true) {
      guard scenePhase == .active, let caregiverFlow else { return }
      while caregiverFlow.logReturn.accepted {
        do { try await Task.sleep(for: caregiverFlow.returnRetryDelay) } catch { return }
        // The retry itself ends this task. It must not cancel what's left to do.
        await Task { await caregiverFlow.retryReturn() }.value
      }
    }
    .onReceive(openToday) { _ in
      routing.open(.today)
    }
    .onChange(of: routing.page, initial: true) { old, new in
      if old != new { store.updateUndoPresentation(visible: false, assistiveTechnology: false) }
      updateUndoAccessibility()
    }
    .onReceive(NotificationCenter.default.publisher(for: Self.voiceOverStatusChanged)) { _ in
      updateUndoAccessibility()
    }
    .onReceive(NotificationCenter.default.publisher(for: Self.switchControlStatusChanged)) { _ in
      updateUndoAccessibility()
    }
    .onOpenURL { routing.open($0) }
    .sensoryFeedback(.success, trigger: store.savedCount)
    .sensoryFeedback(.warning, trigger: store.failedCount)
    // Bodies live in typed methods: inline, they made `body` one expression too slow to type-check under load
    // (nightly run 50558931933: "unable to type-check this expression in reasonable time").
    .onChange(of: store.aggregateSyncStatus) { _, status in
      announceSyncFailure(status)
    }
    .onChange(of: store.failedCount) { announceFailedSave() }
    .task(id: savedBanner.taskID(savedCount: store.savedCount, active: scenePhase == .active)) {
      guard scenePhase == .active, !Task.isCancelled else { return }
      savedBanner.shownCount = store.savedCount
      await showSavedBanner()
    }
    .onChange(of: store.banner) { announceBannerFailure() }
  }

  private var savedMessage: some View {
    SavedMessageLayer(
      store: store, routing: routing, messages: messages, clearance: clearance, pageTop: pageTop,
      footer: footerSpace.footer)
  }

  private func tabs(_ hour: TimelineHour) -> some View {
    TabView(selection: Binding(get: { routing.page }, set: { routing.select($0) })) {
      Tab(value: MainPage.today) {
        page(hour.pageTitle) {
          navigation {
            QuickLogView(
              store: store, flow: caregiverFlow, hour: hour, radial: radial, routing: routing,
              clearance: clearance
            )
            .radialHost(radial)
          }
          .environment(\.idlePageHeight, footerSpace.idleHeight)
        }
      }
      Tab(value: MainPage.trends) {
        page(MainPage.trends.title) {
          navigation {
            EachMinute(store: store) { TrendsScreen(store: store, now: $0, routing: routing) }
          }
          .id(store.eraseGeneration)
        }
      }
      Tab(value: MainPage.settings) {
        page(MainPage.settings.title) {
          SettingsView(store: store, account: account, routing: routing)
            .id(routing.settings.number)
        }
      }
    }
    .onGeometryChange(for: FooterSpace.self) {
      FooterSpace(page: $0.size.height, hasHomeIndicator: $0.safeAreaInsets.bottom > 0)
    } action: {
      footerSpace.page = $0.page
      footerSpace.hasHomeIndicator = $0.hasHomeIndicator
    }
    .overlay(alignment: .bottom) {
      PinnedFooter(
        store: store, routing: routing, flow: caregiverFlow, radial: radial, space: $footerSpace
      )
      .ignoresSafeArea(.keyboard, edges: .bottom)
    }
    .environment(pageTop)
    .overlay { savedMessage }
    .disabled(account.service?.isErasing == true)
    .overlay { RadialOverlay(radial: radial) }
    .onChange(of: isLogBusy, initial: true) { routing.logBusy = $1 }
    .onChange(of: routing.sheetCloses) { UIApplication.shared.closeSheets() }
    .onChange(of: routing.linksOpened) { announcePage(hour) }
  }
}
