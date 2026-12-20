import Core
import SwiftUI

@MainActor
@Observable
final class BottleSheetRequest {
  static let shared = BottleSheetRequest()
  var pending = false

  func canOpen(_ store: QuickLogStore, _ account: AccountHolder, _ sheet: QuickLogSheet?) -> Bool {
    guard pending, store.phase == .ready, account.service?.isErasing != true,
      !store.timelinePastPumpPresented, store.confirmedPumpStop == nil
    else { return false }
    switch sheet {
    case nil, .bottle: return true
    default: return false
    }
  }
}

extension OpenBottleSheetIntent {
  @MainActor static func openBottle() {
    // Cold launch can precede the Today tab's notification subscription.
    BottleSheetRequest.shared.pending = true
    NotificationCenter.default.post(name: OpenTodayForTimerIntent.notification, object: nil)
  }
}

@main
struct ChangelogApp: App {
  @UIApplicationDelegateAdaptor(PracticePushDelegate.self) private var pushDelegate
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
      .task(id: scenePhase) {
        guard scenePhase == .active else { return }
        await PracticePushRuntime.shared.selectForegroundWidget()
      }
  }
}

struct PebbleRoot: View {
  private enum Page { case today, timeline, growth }

  @State private var runtime: PracticePushRuntime
  private var store: QuickLogStore { runtime.store }
  private var caregiverFlow: CaregiverFlow? { runtime.flow }
  private var live: PracticeLiveSync { runtime.live }
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var typeSize
  private var preferences = SettingsPreferences()
  @State private var page: Page = .today
  @State private var account = AccountHolder()
  @State private var nightTabAppearance = NightTabStyle.Appearance()
  @State private var lastFailureAnnouncement: String?
  #if DEBUG && targetEnvironment(simulator)
    @State private var qaReply: String?
  #endif

  init(runtime: PracticePushRuntime) {
    _runtime = State(initialValue: runtime)
  }

  var body: some View {
    @Bindable var store = store
    let clockChange = NotificationCenter.default.publisher(
      for: UIApplication.significantTimeChangeNotification)
    let openToday = NotificationCenter.default.publisher(for: OpenTodayForTimerIntent.notification)
    TimelineView(.everyMinute) { context in
      #if DEBUG && targetEnvironment(simulator)
        let now = QAHooks.date(context.date)
      #else
        let now = context.date
      #endif
      let hour = Calendar.current.component(.hour, from: now)
      let mode = preferences.nightSetting.mode(system: colorScheme, hour: hour)
      let palette = Pebble.palette(for: mode)
      TabView(selection: $page) {
        Tab("Today", systemImage: "clock", value: Page.today) {
          navigation(palette) { QuickLogView(store: store, account: account, now: now) }
        }
        Tab("Timeline", systemImage: "list.bullet", value: Page.timeline) {
          journalNavigation(palette) {
            TimelineScreen(store: store, now: now)
          }
          .id(store.eraseGeneration)
        }
        Tab("Growth", systemImage: "chart.line.uptrend.xyaxis", value: Page.growth) {
          journalNavigation(palette) { GrowthScreen(store: store) }
            .id(store.eraseGeneration)
        }
      }
      .disabled(account.service?.isErasing == true)
      .tabBarMinimizeBehavior(.never)
      .modifier(FeedAccessory(store: store, enabled: useNativeAccessory && showsAccessory))
      .pumpStopSheet(store: store)
      .sheet(isPresented: $store.timelinePastPumpPresented) {
        PumpEntrySheet(mode: .past, store: store)
      }
      .fontDesign(.rounded)
      .tint(palette.tabSelected)
      .environment(\.pebbleMode, mode)
      .environment(\.pebblePalette, palette)
      .environment(\.erasePhone, erasePhoneAction)
      .preferredColorScheme(mode == .night ? .dark : nil)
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
    .onReceive(clockChange) { _ in
      Task { await store.refreshEstimate() }
    }
    .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
      Task { await store.refreshEstimate() }
    }
    .task(id: scenePhase == .active ? store.estimateNow : nil) {
      guard scenePhase == .active else { return }
      await store.refreshAtNextFeedStart()
    }
    .task { await BackupFiles.shared.cleanStaleExports() }
    .environment(live)
    .task {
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
    .task(id: scenePhase == .active ? runtime.member : nil) {
      guard let caregiverFlow, let member = runtime.member else {
        await live.stop()
        return
      }
      guard scenePhase == .active else {
        live.suspend()
        return
      }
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
    .onReceive(openToday) { _ in
      page = .today
    }
    .onOpenURL { url in
      if url == CareWidgetFile.todayURL {
        NotificationCenter.default.post(name: OpenTodayForTimerIntent.notification, object: nil)
      }
    }
    .sensoryFeedback(.success, trigger: store.savedCount)
    .sensoryFeedback(.warning, trigger: store.failedCount)
    // Bodies live in typed methods: inline, they made `body` one expression too slow to type-check under load
    // (nightly run 50558931933: "unable to type-check this expression in reasonable time").
    .onChange(of: store.aggregateSyncStatus) { previous, status in
      announceSync(from: previous, to: status)
    }
    .onChange(of: store.failedCount) { announceFailedSave() }
    .task(id: store.savedCount) { await showSavedBanner() }
    .onChange(of: store.banner) { announceBannerFailure() }
  }
}

extension PebbleRoot {
  private func announceSync(from previous: SyncStatus?, to status: SyncStatus?) {
    guard scenePhase == .active, let previous, let status else { return }
    if status == .failed {
      AccessibilityNotification.Announcement("Couldn't sync. Tap to retry.").post()
    } else if status == .synced, previous == .failed {
      AccessibilityNotification.Announcement("All entries synced").post()
    }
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
    if scenePhase == .active {
      AccessibilityNotification.Announcement(
        event.saveAnnouncement(
          summary: store.summary, resumedNursing: store.resumedNursing,
          endedAt: store.timeline.session(event.id)?.end)
      ).post()
    }
    #if DEBUG && targetEnvironment(simulator)
      if SyntheticSaveScenario.current?.keepSavedBanner == true { return }
    #endif
    do {
      let delay: Duration = if case .nursingStop = event.kind { .seconds(8) } else { .seconds(4) }
      try await Task.sleep(for: delay)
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

  private var erasePhoneAction: (@MainActor @Sendable () async throws -> Void)? {
    guard let account = account.service, store.accountFiles != nil else { return nil }
    return { try await account.erasePhone() }
  }

  private var showsAccessory: Bool {
    page != .today && scenePhase == .active
      && (store.summary?.openNursing != nil || store.summary?.openPump != nil)
  }

  private func journalNavigation<Content: View>(
    _ palette: PebblePalette, @ViewBuilder content: () -> Content
  ) -> some View {
    navigation(palette) {
      if typeSize.isAccessibilitySize {
        VStack(spacing: 0) {
          content().clipped()
          if showsAccessory {
            RunningFeedAccessory(store: store).pinnedFeedTray()
          }
        }
      } else {
        content()
          .safeAreaInset(edge: .bottom, spacing: 0) {
            if !useNativeAccessory, showsAccessory {
              RunningFeedAccessory(store: store).background(.bar)
            }
          }
      }
    }
  }

  private var useNativeAccessory: Bool {
    !typeSize.isAccessibilitySize
  }

  private var failureAnnouncement: String? {
    switch store.banner {
    case .alreadyStopped(let author, let date): return alreadyStoppedMessage(by: author, at: date)
    case .staleStop(let message): return message
    case .rejected(let reason): return "Change not saved. \(reason)"
    case .unreadable: return "Can't read your journal. Reload it to keep logging."
    case .alreadySaved: return "Already saved. You can remove this entry in Timeline."
    default: return nil
    }
  }

  private struct FeedAccessory: ViewModifier {
    let store: QuickLogStore
    let enabled: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
      if !typeSize.isAccessibilitySize {
        content.tabViewBottomAccessory(isEnabled: enabled) {
          if enabled { RunningFeedAccessory(store: store) }
        }
      } else {
        content
      }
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
          NightTabStyle(appearance: nightTabAppearance)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }
  }
}

extension View {
  func pebbleInlineTitleColor() -> some View { modifier(PebbleInlineTitleColor()) }
}

private struct PebbleInlineTitleColor: ViewModifier {
  @Environment(\.pebblePalette) private var palette

  func body(content: Content) -> some View {
    content.background {
      NavigationTitleStyle(color: UIColor(palette.textPrimary))
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
  }
}

private struct NavigationTitleStyle: UIViewControllerRepresentable {
  let color: UIColor

  func makeUIViewController(context: Context) -> Controller { Controller() }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.titleColor = color
    controller.apply()
  }

  final class Controller: UIViewController {
    var titleColor = UIColor.label

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      apply()
    }

    func apply() {
      guard let item = navigationController?.topViewController?.navigationItem else { return }
      let appearance = UINavigationBarAppearance()
      appearance.configureWithTransparentBackground()
      let title = UIFont.systemFont(ofSize: 34, weight: .bold)
      let descriptor = title.fontDescriptor.withDesign(.rounded) ?? title.fontDescriptor
      appearance.largeTitleTextAttributes = [
        .font: UIFont(descriptor: descriptor, size: 0), .foregroundColor: titleColor,
      ]
      appearance.titleTextAttributes = [.foregroundColor: titleColor]
      item.scrollEdgeAppearance = appearance
      item.standardAppearance = appearance
    }
  }
}

extension NightSetting {
  func mode(system: ColorScheme, hour: Int) -> PebbleMode {
    if self == .on || (self == .automatic && (hour >= 22 || hour < 6)) { return .night }
    return system == .dark ? .dark : .light
  }
}
