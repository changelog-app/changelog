import Core
import SwiftUI

@main
struct ChangelogApp: App {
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
  @State private var store: QuickLogStore = {
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.enabled { return QAHooks.makeStore() }
      if let scenario = SyntheticSaveScenario.current {
        return QuickLogStore(
          journal: scenario.journal,
          publisher: SnapshotPublisher(write: { _ in }, reload: {}))
      }
    #endif
    return QuickLogStore(journal: CareJournal.shared)
  }()

  var body: some View { PebbleRoot(store: store) }
}

struct PebbleRoot: View {
  private enum Page { case today, timeline, growth, more }

  let store: QuickLogStore
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var typeSize
  @AppStorage("nightPalette") private var nightSetting = NightSetting.automatic
  @State private var page: Page = .today
  @State private var account: (any AccountService)?
  @State private var erasing = false
  @State private var caregiverFlow: CaregiverFlow?
  @State private var live = PracticeLiveSync()
  @State private var nightTabAppearance = NightTabStyle.Appearance()
  @State private var lastFailureAnnouncement: String?
  #if DEBUG && targetEnvironment(simulator)
    @State private var qaReply: String?
  #endif

  init(store: QuickLogStore) {
    self.store = store
  }

  var body: some View {
    @Bindable var store = store
    let openToday = NotificationCenter.default.publisher(for: OpenTodayForTimerIntent.notification)
    TimelineView(.everyMinute) { context in
      #if DEBUG && targetEnvironment(simulator)
        let now = QAHooks.date(context.date)
      #else
        let now = context.date
      #endif
      let hour = Calendar.current.component(.hour, from: now)
      let mode = nightSetting.mode(system: colorScheme, hour: hour)
      let palette = Pebble.palette(for: mode)
      TabView(selection: $page) {
        Tab("Today", systemImage: "clock", value: Page.today) {
          navigation(palette) { QuickLogView(store: store, now: now) }
            .id(store.eraseGeneration)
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
        Tab("More", systemImage: "ellipsis", value: Page.more) {
          journalNavigation(palette) {
            MoreScreen(store: store, account: account, caregiverFlow: caregiverFlow)
          }
        }
      }
      .disabled(erasing)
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
      }
    #endif
    .task(id: scenePhase) {
      guard scenePhase == .active else { return }
      #if DEBUG && targetEnvironment(simulator)
        if qaReply == nil { qaReply = await QAHooks.shortcutReply() }
      #endif
      await store.refresh()
    }
    .task { await BackupFiles.shared.cleanStaleExports() }
    .environment(live)
    .task {
      if account == nil {
        let service = AccountServices.make(
          stopSync: { await live.stop() },
          cleanup: { erase in
            if erase { await caregiverFlow?.drainForErase() }
            try await store.cleanUpAccount(eraseThisIPhone: erase)
          })
        account = service
        if let directory = store.accountFiles?.directory {
          caregiverFlow = CaregiversScreen.makeFlow(
            store: store, account: service, directory: directory, stopSync: { await live.stop() })
          if caregiverFlow?.currentUser == nil { await caregiverFlow?.refresh() }
        }
      }
      if let caregiverFlow { await live.observeAccounts(flow: caregiverFlow) }
    }
    .task(id: scenePhase == .active ? caregiverFlow?.liveMembership : nil) {
      guard scenePhase == .active, let caregiverFlow, let member = caregiverFlow.liveMembership
      else {
        await live.stop()
        return
      }
      await live.start(flow: caregiverFlow, member: member)
    }
    .task(id: scenePhase == .active ? caregiverFlow?.currentUser : nil) {
      guard scenePhase == .active, let caregiverFlow else { return }
      await caregiverFlow.refresh()
      guard caregiverFlow.currentUser != nil else { return }
      while !Task.isCancelled {
        do { try await Task.sleep(for: membershipInterval) } catch { return }
        await caregiverFlow.checkMembership()
      }
    }
    .onReceive(openToday) { _ in
      page = .today
    }
    .sensoryFeedback(.success, trigger: store.savedCount)
    .sensoryFeedback(.warning, trigger: store.failedCount)
    .onChange(of: store.aggregateSyncStatus) { previous, status in
      guard scenePhase == .active, let previous, let status else { return }
      if status == .failed {
        AccessibilityNotification.Announcement("Couldn't sync. Tap to retry.").post()
      } else if status == .synced, previous == .failed {
        AccessibilityNotification.Announcement("All entries synced").post()
      }
    }
    .onChange(of: store.failedCount) {
      guard scenePhase == .active, store.phase == .ready, store.banner == nil,
        let event = store.failures.last
      else { return }
      AccessibilityNotification.Announcement(
        "\(event.failedTitle). Your entry is kept on this screen. Retry or discard."
      ).post()
    }
    .task(id: store.savedCount) {
      guard case .saved(let event) = store.banner else { return }
      if scenePhase == .active {
        AccessibilityNotification.Announcement(announcement(for: event)).post()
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
    .onChange(of: store.banner) {
      if store.phase == .ready { lastFailureAnnouncement = nil }
      guard scenePhase == .active, let failureAnnouncement,
        lastFailureAnnouncement != failureAnnouncement
      else { return }
      AccessibilityNotification.Announcement(failureAnnouncement).post()
      lastFailureAnnouncement = failureAnnouncement
    }
  }

  private var membershipInterval: Duration {
    #if DEBUG && targetEnvironment(simulator)
      if CaregiverQA.pollForRemoval { return .seconds(1) }
    #endif
    return .seconds(300)
  }

  private var erasePhoneAction: (@MainActor @Sendable () async throws -> Void)? {
    guard let account, store.accountFiles != nil else { return nil }
    return {
      guard !erasing else { throw AccountRequestError.unavailable }
      erasing = true
      defer { erasing = false }
      try await account.erasePhone()
    }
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

  private func announcement(for event: CareEvent) -> String {
    switch event.kind {
    case .pumpStop where store.summary?.openNursing != nil: "Pumping stopped. Nursing continues."
    case .nursingStop where store.summary?.openPump != nil: "Nursing stopped. Pumping continues."
    case .stopUndone: store.resumedNursing ? "Nursing resumed" : "Pumping resumed"
    default: event.savedTitle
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
