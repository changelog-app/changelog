import Core
import SwiftUI

struct CaregiversScreen: View {
  typealias Size = Pebble.Size.SettingsGroup
  @Environment(\.pebblePalette) var palette
  @Environment(\.dynamicTypeSize) var typeSize
  @Environment(PracticeLiveSync.self) private var live
  let flow: CaregiverFlow
  let store: QuickLogStore
  /// The introduction only joins: no status, sharing or exit.
  let joins: Bool
  /// Opened in the introduction for a new log of one's own.
  private let startsNew: Bool
  @State private var scanner = false
  @State private var scanningKey: KeyWait?
  @State private var question: CaregiverFlow.GiveUp?
  @State private var name: String
  @State var confirmation: ExitConfirmation?
  @FocusState private var editingName: Bool
  @Environment(\.pebbleMode) private var mode
  @Environment(\.scenePhase) private var scenePhase
  @ScaledMetric(relativeTo: .body) private var signInHeight = Pebble.Size.minTapTarget

  init(flow: CaregiverFlow, store: QuickLogStore, joins: Bool = false) {
    self.flow = flow
    self.store = store
    self.joins = joins
    startsNew = flow.startsNewLog
    _name = State(initialValue: joins && !flow.startsNewLog ? "Partner" : "Caregiver")
  }

  static func makeFlow(
    store: QuickLogStore, account: any AccountService, directory: URL,
    stopSync: @escaping () async -> Void
  ) -> CaregiverFlow {
    var client: MembershipClient?
    var prepare: CaregiverFlow.PrepareSharing = { try await $0.prepareSharing() }
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.enabled {
        client = CaregiverQA.client(directory: directory, journal: store.sharingSourceJournal)
        if CaregiverQA.failUpgrade { prepare = CaregiverQA.interruptUpgrade }
      } else {
        client = .live
      }
    #else
      client = .live
    #endif
    return CaregiverFlow(
      account: account, client: client, directory: directory, project: CaregiverIdentity.project,
      realJournal: store.sharingSourceJournal, recoveryKey: CaregiverIdentity.recoveryKey,
      prepareSharing: prepare, refreshJournal: store.refreshAfterJoin, stopSync: stopSync)
  }

  var body: some View {
    page
      .modifier(
        KeyWaiting(
          flow: flow, waits: flow.lostKey(live), scanning: $scanningKey, question: $question,
          started: {})
      )
      .onChange(of: flow.startsNewLog) { if $1 { name = "Caregiver" } }
  }

  @ViewBuilder private var page: some View {
    let status = flow.displayStatus(live: live)
    let title =
      joins ? (startsNew ? "New shared log" : "Join a log") : "Caregivers"
    SettingsPage(title: title, spacing: Size.sectionGap) {
      if !joins { SharingStatusRow(flow: flow, status: status, store: store) }
      SharedLogReturnSection(flow: flow)
      if !joins, flow.sharingSwitch != nil, flow.record == nil {
        SettingsFootnote {
          Text(CaregiverFlow.switchMessage).accessibilityIdentifier("caregiverSwitch")
        }
      }
      SharingPauseSection(flow: flow) {
        scanningKey = $0
      } startNew: { log in
        Task { question = await flow.askGiveUp(log) }
      }
      VStack(alignment: .leading, spacing: Size.footnoteGap) {
        switch flow.account.state {
        case .notConfigured:
          SettingsFootnote { Text("Sync isn't set up in this build.") }
        case .recoveryUnavailable, .deletionRecovery:
          SettingsFootnote { Text("Open Account to finish your account request before sharing.") }
        case .signedOut, .signedIn:
          if flow.accountChanged {
            ProgressView("Checking account")
          } else if flow.available {
            VStack(alignment: .leading, spacing: Size.sectionGap) { content }.disabled(flow.busy)
          } else {
            SettingsFootnote { Text("Sharing isn't available for this journal.") }
          }
        }
      }
      if waiting { ProgressView("Please wait") }
      if let message = feedback {
        SettingsFootnote { Text(message).accessibilityIdentifier("caregiverError") }
      }
      if !joins { exitTray.disabled(flow.busy) }
    }
    .overlay {
      // The code holds the key, and iOS keeps a picture for the app switcher.
      if flow.coversCode(active: scenePhase == .active) {
        palette.background.ignoresSafeArea()
      }
    }
    .modifier(LogReturnAnnouncement(flow: flow))
    .modifier(BirthDetailsAddQuestion(flow: flow, store: store))
    .navigationBarBackButtonHidden(waiting)
    .refreshable { await flow.refresh() }
    .task {
      if case .opening = flow.page, !flow.busy { await flow.refresh() }
    }
    .onChange(of: flow.currentUser) { previous, current in
      if previous != nil, previous != current {
        name = joins ? "Partner" : "Caregiver"
        scanner = false
        confirmation = nil
      }
    }
    .onChange(of: flow.enrollment) { confirmation = nil }
    .alert(
      confirmation?.title ?? "",
      isPresented: Binding(
        get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
      presenting: confirmation
    ) { item in
      Button(item.button, role: .destructive) {
        Task { await flow.confirm(item.action, enrollment: item.enrollment) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { item in
      Text(item.message)
    }
    .onChange(of: feedback) {
      if let message = feedback {
        AccessibilityNotification.Announcement(message).post()
      }
    }
    .sheet(isPresented: $scanner) {
      CaregiverScanner { value in
        name = "Partner"
        Task { await flow.scan(value) }
      }
    }
  }

  private var waiting: Bool { flow.busy && flow.logReturn.phase == nil }

  private var feedback: String? {
    if case .unusableInvite = flow.page { return flow.codeRefusal }
    return flow.membershipFailure == nil ? flow.message : nil
  }
}

extension CaregiversScreen {
  @ViewBuilder private var content: some View {
    switch flow.page {
    case .opening:
      if !flow.busy, flow.membershipFailure == nil {
        SettingsTray(title: "Shared log") { refreshButton }
      }
    case .home:
      if flow.logReturn.phase == nil, !joins { share(ended: false) }
    case .ended: if !joins { share(ended: true) }
    case .create: profile(joining: false)
    case .checkingInvite, .join: profile(joining: true)
    case .unusableInvite:
      SettingsTray(title: "Invite") {
        settingsButton("Scan again", symbol: "qrcode.viewfinder") { scanner = true }
          .accessibilityIdentifier("caregiverScanAgain")
        settingsButton("Cancel", symbol: "xmark") { flow.cancelProfile() }
      }
    case .owner:
      CaregiverOwnerInvite(flow: flow)
        .id(flow.enrollment)
      keyCodeTray
      membersTray
    case .choice(let summary):
      historyTray(summary: summary)
    case .joined(let conflicts):
      VStack(alignment: .leading, spacing: Size.footnoteGap) {
        SettingsTray(title: "Shared log") {
          heading("You’ve joined the log.", "person.2", "caregiverJoined")
        }
        if let conflicts {
          SettingsFootnote {
            Text(Self.conflictMessage(conflicts)).accessibilityIdentifier("caregiverConflicts")
          }
        }
      }
      keyCodeTray
      membersTray
    }
  }

  @ViewBuilder private func share(ended: Bool) -> some View {
    if ended {
      SettingsFootnote {
        Text("Sharing ended. Entries stay on this iPhone.")
          .accessibilityIdentifier("caregiverSharingEnded")
      }
    }
    SettingsTray(title: "Share") {
      if ended { joinButton }
      settingsButton(
        ended ? "Start a new shared log" : "Create a shared log", symbol: "person.2.badge.plus",
        subtitle: "I’ll show the code"
      ) {
        name = "Caregiver"
        flow.startCreate()
      }
      .accessibilityIdentifier(ended ? "caregiverRestart" : "caregiverCreate")
      if !ended { joinButton }
    }
  }

  private var joinButton: some View {
    settingsButton(
      "Join a partner’s log", symbol: "qrcode.viewfinder",
      subtitle: flow.sharingEnded ? "Scan a new invite" : "I have a code"
    ) { scanner = true }
    .accessibilityIdentifier("caregiverJoin")
  }

  @ViewBuilder private func profile(joining: Bool) -> some View {
    if flow.account.state != .signedIn {
      VStack(alignment: .leading, spacing: Size.footnoteGap) {
        AppleSignInControl(style: mode == .light ? .black : .white) {
          Task { await flow.signIn() }
        }
        .id(mode == .light)
        .frame(height: max(signInHeight, Pebble.Size.minTapTarget))
        SettingsFootnote {
          Text(joining ? "Sign in to join the shared log." : "Sign in to create your log.")
        }
      }
    } else if needsName {
      VStack(alignment: .leading, spacing: Size.footnoteGap) {
        SettingsTray(title: "What should your partner call you?") {
          TextField("Display name", text: $name)
            .padding(Size.rowPadding)
            .frame(minHeight: Size.rowMinHeight)
            .accessibilityLabel("Display name")
            .accessibilityIdentifier("caregiverName")
            .focused($editingName)
            .onChange(of: name) { flow.detailsQuestion = nil }
            .submitLabel(.done)
            .onSubmit { editingName = false }
        }
        SettingsFootnote { Text("Use 1 to 40 characters. A nickname is fine.") }
        if !joining { uploadNotice }
      }
    }
    if case .join = flow.page, flow.membershipFailure == nil { joinNotice }
    if let question = flow.detailsQuestion {
      BirthDetailsCreateQuestion(flow: flow, question: question)
    } else if !joins || flow.account.state == .signedIn {
      submitTray(joining: joining)
    }
  }

  private func submitTray(joining: Bool) -> some View {
    SettingsTray(title: "Shared log") {
      if flow.account.state == .signedIn {
        if flow.membershipFailure != nil {
          SettingsRow(title: "Retry the sharing check above to continue.", symbol: "arrow.up") {}
        } else if case .checkingInvite = flow.page {
          if !flow.busy { refreshButton }
        } else {
          action(joining ? "Join log" : "Create log", "person.2.badge.plus", "caregiverSubmit") {
            editingName = false
            await flow.submit(name: name)
          }
          .disabled(!validName)
        }
      }
      // The first run's sheet has Close instead.
      if !joins { settingsButton("Cancel", symbol: "xmark") { flow.cancelProfile() } }
    }
  }

  private var needsName: Bool {
    switch flow.page {
    case .create, .join: true
    default: false
    }
  }

  private var validName: Bool {
    (1...40).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count)
  }

  private var uploadNotice: some View {
    SettingsFootnote {
      Text(
        """
        \(SharingTexts.create)

        Your existing and new entries will upload. They may include entries and notes from \
        earlier shared logs. Entries you already removed stay on this iPhone.
        """
      )
      .accessibilityIdentifier("caregiverUpload")
    }
  }

  private var joinNotice: some View {
    SettingsFootnote {
      Text("Checking the code didn’t use it. You can read the log as soon as you join.")
    }
  }

  @ViewBuilder private var keyCodeTray: some View {
    if !flow.lostKey(live) { CaregiverKeyCode(flow: flow) }
  }

  @ViewBuilder private var membersTray: some View {
    if let roster = flow.roster {
      SettingsTray(title: "Members") {
        ForEach(roster) { entry in memberRow(entry) }
        refreshButton
      }
    }
  }
}

extension CaregiversScreen {
  private var refreshButton: some View {
    action("Refresh", "arrow.clockwise", "caregiverRefresh") { await flow.refresh() }
  }

  private func heading(_ title: String, _ symbol: String, _ id: String) -> some View {
    SettingsRow(title: "\(title)", symbol: symbol) {}
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isHeader)
      .accessibilityIdentifier(id)
  }

  private func action(
    _ title: String, _ symbol: String, _ id: String, perform: @escaping @MainActor () async -> Void
  ) -> some View {
    settingsButton(title, symbol: symbol) { Task { await perform() } }
      .accessibilityIdentifier(id)
  }

  private static func conflictMessage(_ count: Int) -> String {
    switch count {
    case 0: "No conflicts."
    case 1: "1 conflict. This iPhone kept the entry it already had."
    default: "\(count) conflicts. This iPhone kept the entries it already had."
    }
  }
}
