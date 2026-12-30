import Core
import SwiftUI
import UIKit

@main
struct ChangelogApp: App {
  @UIApplicationDelegateAdaptor(PracticePushDelegate.self) private var pushDelegate

  init() {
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
  private var store: QuickLogStore { runtime.store }
  private var caregiverFlow: CaregiverFlow? { runtime.flow }
  private var live: PracticeLiveSync { runtime.live }
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var systemTypeSize
  @State private var routing = MainScreenRouting()
  @State private var clearance = ListClearance()
  @State private var radial = RadialInteraction()
  @State private var stopAccessibilityFocus = StopAccessibilityFocus()
  @State private var account = AccountHolder()
  @State private var savedBanner = SavedBannerPresentation()
  @State private var lastFailureAnnouncement: String?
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

  private var typeSize: DynamicTypeSize {
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.testDynamicType { return qaPresentation.typeSize }
    #endif
    return systemTypeSize
  }

  private var journal: some View {
    let openToday = NotificationCenter.default.publisher(for: OpenTodayForTimerIntent.notification)
    return TimelineView(.everyMinute) { context in
      #if DEBUG && targetEnvironment(simulator)
        let now = QAHooks.date(store.journalNow(tick: context.date))
        let hour = QAHooks.appearanceHour ?? Calendar.current.component(.hour, from: now)
      #else
        let now = store.journalNow(tick: context.date)
        let hour = Calendar.current.component(.hour, from: now)
      #endif
      let preferredScheme = PebbleMode.preferredScheme(hour: hour)
      let mode: PebbleMode = (preferredScheme ?? colorScheme) == .dark ? .dark : .light
      let palette = Pebble.palette(for: mode)
      TabView(selection: Binding(get: { routing.page }, set: { routing.select($0) })) {
        Tab("Today", systemImage: "clock", value: MainPage.today) {
          navigation(palette) {
            withPinnedStop(includesSwitch: true) {
              QuickLogView(
                store: store, account: account, now: now, radial: radial, routing: routing,
                clearance: clearance)
            }
            .radialHost(radial)
          }
          .environment(\.ownsStopFocus, routing.page == .today)
        }
        Tab("Trends", systemImage: "chart.bar", value: MainPage.trends) {
          navigation(palette) {
            withPinnedStop(includesSwitch: false) { TrendsScreen(store: store, now: now) }
          }
          .environment(\.ownsStopFocus, routing.page == .trends)
          .id(store.eraseGeneration)
        }
      }
      .disabled(account.service?.isErasing == true)
      .tabBarMinimizeBehavior(.never)
      .modifier(
        StopAccessory(
          store: store, routing: routing, clearance: clearance, radial: radial, typeSize: typeSize)
      )
      .overlay { RadialOverlay(radial: radial) }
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
      if !member.practice { await store.restoreRealTimers(author: member.join) }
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
        await caregiverFlow.checkMembership()
      }
    }
    .task(id: scenePhase == .active && caregiverFlow?.logReturn.accepted == true) {
      guard scenePhase == .active, let caregiverFlow else { return }
      while caregiverFlow.logReturn.accepted {
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
        // The retry itself ends this task. It must not cancel what's left to do.
        await Task { await caregiverFlow.retryReturn() }.value
      }
    }
    .onReceive(openToday) { _ in
      routing.openToday()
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
}

extension PebbleRoot {
  private static let voiceOverStatusChanged = UIAccessibility.voiceOverStatusDidChangeNotification
  private static let switchControlStatusChanged =
    UIAccessibility.switchControlStatusDidChangeNotification

  private func updateUndoAccessibility() {
    store.updateUndoPresentation(
      visible: true,
      assistiveTechnology: UIAccessibility.isVoiceOverRunning
        || UIAccessibility.isSwitchControlRunning)
  }

  private func announceSyncFailure(_ status: SyncStatus?) {
    guard scenePhase == .active, status == .failed else { return }
    AccessibilityNotification.Announcement("Couldn't sync. Tap to retry.").post()
  }

  private func announceFailedSave() {
    guard scenePhase == .active, store.phase == .ready, store.banner == nil,
      let event = store.failures.last
    else { return }
    AccessibilityNotification.Announcement(
      "\(event.failedTitle). Your entry is kept on this screen. Retry or discard."
    ).post()
  }

  private func showSavedBanner() async {
    guard case .saved(let event) = store.banner else { return }
    let receipt = routing.page == .today ? store.receipt : nil
    if scenePhase == .active {
      AccessibilityNotification.Announcement(
        receipt.map { AttributedString($0.announcement) } ?? store.savedAnnouncement(for: event)
      ).post()
    }
    #if DEBUG && targetEnvironment(simulator)
      if SyntheticSaveScenario.current?.keepSavedBanner == true { return }
    #endif
    do {
      try await Task.sleep(for: store.savedBannerDuration(for: event, receipt: receipt))
      store.dismissSaved(event.id)
    } catch {}
  }

  private func announceBannerFailure() {
    if store.phase == .ready { lastFailureAnnouncement = nil }
    guard scenePhase == .active, let failureAnnouncement,
      lastFailureAnnouncement != failureAnnouncement
    else { return }
    AccessibilityNotification.Announcement(failureAnnouncement).post()
    lastFailureAnnouncement = failureAnnouncement
  }

  private var membershipInterval: Duration {
    #if DEBUG && targetEnvironment(simulator)
      if CaregiverQA.pollForRemoval { return .seconds(1) }
    #endif
    return .seconds(300)
  }

  private var erasePhoneAction: ErasePhoneAction? {
    guard let account = account.service, store.accountFiles != nil else { return nil }
    return { try await account.erasePhone() }
  }

  private func withPinnedStop<Content: View>(
    includesSwitch: Bool, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(spacing: 0) {
      // Keep the sheet owner mounted. At standard sizes, clip outside the visible screen.
      content().clipShape(Rectangle().inset(by: typeSize.isAccessibilitySize ? 0 : -4096))
      if typeSize.isAccessibilitySize, store.summary?.openNursing != nil {
        RunningFeedAccessory(store: store, includesSwitch: includesSwitch).pinnedFeedTray()
      }
    }
  }

  private var failureAnnouncement: String? {
    switch store.banner {
    case .alreadyStopped(let author, let date): return alreadyStoppedMessage(by: author, at: date)
    case .staleStop(let message): return message
    case .rejected(let reason): return "Change not saved. \(reason)"
    case .unreadable: return "Can't read your journal. Reload it to keep logging."
    case .alreadySaved: return "Already saved. You can remove this entry in Today."
    default: return nil
    }
  }

  private func navigation<Content: View>(
    _ palette: PebblePalette, @ViewBuilder content: () -> Content
  ) -> some View {
    NavigationStack {
      content()
        .background {
          PebbleBackground()
          NavigationTitleStyle(color: UIColor(palette.textPrimary))
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }
  }
}
