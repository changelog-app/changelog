import Core
import SwiftUI

struct CaregiversScreen: View {
  typealias Size = Pebble.Size.SettingsGroup
  @Environment(\.pebblePalette) var palette
  @Environment(\.dynamicTypeSize) var typeSize
  @Environment(PracticeLiveSync.self) private var live
  let flow: CaregiverFlow
  @State private var scanner = false
  @State private var name = "Caregiver"
  @State var confirmation: ExitConfirmation?
  @FocusState private var editingName: Bool
  @Environment(\.pebbleMode) private var mode
  @ScaledMetric(relativeTo: .body) private var signInHeight = Pebble.Size.minTapTarget

  init(flow: CaregiverFlow) {
    self.flow = flow
  }

  static func makeFlow(
    store: QuickLogStore, account: any AccountService, directory: URL,
    stopSync: @escaping () async -> Void
  ) -> CaregiverFlow {
    var client: (any MembershipClient)?
    var prepare: CaregiverFlow.PrepareSharing = { try await $0.prepareSharing() }
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.enabled {
        client = CaregiverQA.client(directory: directory)
        if CaregiverQA.failUpgrade { prepare = CaregiverQA.interruptUpgrade }
      } else {
        client = LiveMembershipClient()
      }
    #else
      client = LiveMembershipClient()
    #endif
    return CaregiverFlow(
      account: account, client: client, directory: directory, project: CaregiverIdentity.project,
      realJournal: store.sharingSourceJournal, recoveryKey: CaregiverIdentity.recoveryKey,
      prepareSharing: prepare, refreshJournal: store.refresh, stopSync: stopSync)
  }

  var body: some View {
    let status = flow.displayStatus(live: live)
    SettingsPage(title: "Caregivers", spacing: Size.sectionGap) {
      SharingStatusRow(flow: flow, status: status)
      practiceTray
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
      if flow.busy { ProgressView("Please wait") }
      if let message = feedback {
        SettingsFootnote { Text(message).accessibilityIdentifier("caregiverError") }
      }
      dataTray.disabled(flow.busy)
    }
    .navigationBarBackButtonHidden(flow.busy)
    .refreshable { await flow.refresh() }
    .task {
      if case .opening = flow.page, !flow.busy { await flow.refresh() }
    }
    .onChange(of: flow.currentUser) { previous, current in
      if previous != nil, previous != current {
        name = "Caregiver"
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

  private var feedback: String? {
    if case .unusableInvite = flow.page { return CaregiverFlow.unusableInviteMessage }
    return flow.membershipFailure == nil ? flow.message : nil
  }
}

extension CaregiversScreen {
  // Launch: remove (sync-design §15).
  @ViewBuilder private var practiceTray: some View {
    if !SyncPolicy.realDataEnabled, !flow.sharingEnded, let member = flow.liveMembership {
      SettingsTray(title: "Practice") {
        settingsLink(
          "Practice journal", subtitle: "Try a feed or log a wet diaper", symbol: "book"
        ) {
          PracticeJournalPage(flow: flow, member: member)
        }
        .accessibilityIdentifier("caregiverPracticeJournal")
        .id(member.join)
      }
      .disabled(flow.busy)
    }
  }

  @ViewBuilder private var content: some View {
    switch flow.page {
    case .opening:
      if !flow.busy, flow.membershipFailure == nil {
        SettingsTray(title: "Shared log") { refreshButton }
      }
    case .home: share(ended: false)
    case .ended: share(ended: true)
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
      membersTray
    case .choice(let summary):
      VStack(alignment: .leading, spacing: Size.footnoteGap) {
        SettingsTray(title: "Entries on this iPhone") {
          heading(Self.prompt(summary), "book.closed", "caregiverSummary")
          action("Add", "plus.circle", "caregiverAdd") { await flow.choose(.add) }
          action("Archive", "archivebox", "caregiverArchive") { await flow.choose(.archive) }
        }
        SettingsFootnote {
          Text(
            "Add puts these entries in the shared log. If entries with the same ID differ, this iPhone keeps its copy."
          )
        }
        SettingsFootnote {
          Text(
            "Archive keeps a copy on this iPhone for export and hides the entries from the shared timeline."
          )
        }
      }
    case .resuming(let choice):
      SettingsTray(title: "Shared log") {
        heading(
          choice == .add ? "Finish adding your entries." : "Finish archiving your entries.",
          choice == .add ? "plus.circle" : "archivebox", "caregiverResumeChoice")
        action("Continue", "arrow.right", "caregiverResume") { await flow.choose(choice) }
      }
    case .joined(let count, let conflicts):
      VStack(alignment: .leading, spacing: Size.footnoteGap) {
        SettingsTray(title: "Shared log") {
          heading("You’ve joined the log.", "person.2", "caregiverJoined")
        }
        SettingsFootnote {
          Text(
            count == 1
              ? "1 entry in this log on your iPhone."
              : "\(count) entries in this log on your iPhone."
          )
          .accessibilityIdentifier("caregiverPracticeCount")
        }
        if let conflicts {
          SettingsFootnote {
            Text(Self.conflictMessage(conflicts)).accessibilityIdentifier("caregiverConflicts")
          }
        }
      }
      membersTray
    }
  }

  private func share(ended: Bool) -> some View {
    let create =
      SyncPolicy.realDataEnabled ? "Create a shared log" : "Start a practice log"
    return SettingsTray(title: "Share") {
      if ended {
        heading("Sharing ended. Entries stay on this iPhone.", "iphone", "caregiverSharingEnded")
        joinButton
      }
      settingsButton(
        ended ? "Start a new shared log" : create, symbol: "person.2.badge.plus",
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
      SyncPolicy.realDataEnabled || flow.sharingEnded ? "Join a partner’s log" : "Scan an invite",
      symbol: "qrcode.viewfinder", subtitle: "I have a code"
    ) { scanner = true }
    .accessibilityHint("Scan a new invite")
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
            .submitLabel(.done)
            .onSubmit { editingName = false }
        }
        SettingsFootnote { Text("Use 1 to 40 characters. A nickname is fine.") }
        if !joining { uploadNotice }
      }
    }
    if case .join = flow.page, flow.membershipFailure == nil { joinNotice }
    SettingsTray(title: "Shared log") {
      if flow.account.state == .signedIn {
        if flow.membershipFailure != nil {
          SettingsRow(title: "Retry the sharing check above to continue.", symbol: "arrow.up") {}
        } else if case .checkingInvite = flow.page {
          if !flow.busy { refreshButton }
        } else if case .join(let existing?) = flow.page {
          action("Join as \(existing)", "person.badge.plus", "caregiverSubmit") {
            await flow.submit(name: existing)
          }
        } else {
          action(joining ? "Join log" : "Create log", "person.2.badge.plus", "caregiverSubmit") {
            editingName = false
            await flow.submit(name: name)
          }
          .disabled(!validName)
        }
      }
      settingsButton("Cancel", symbol: "xmark") { flow.cancelProfile() }
    }
  }

  private var needsName: Bool {
    switch flow.page {
    case .create, .join(nil): true
    default: false
    }
  }

  private var validName: Bool {
    (1...40).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count)
  }

  private var uploadNotice: some View {
    SettingsFootnote {
      Text(
        SyncPolicy.realDataEnabled
          ? "Your existing and new journal entries will upload to the shared log."
          : "Only new practice entries upload. Entries already on this iPhone stay here."
      )
      .accessibilityIdentifier("caregiverUpload")
    }
  }

  private var joinNotice: some View {
    SettingsFootnote {
      Text("Checking the code didn’t use it. You can read the log as soon as you join.")
    }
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

  private static func prompt(_ summary: JoinSummary) -> String {
    guard let first = summary.firstDay, let last = summary.lastDay else {
      return "This iPhone has no entries. How would you like to join?"
    }
    let style = Date.FormatStyle().month(.abbreviated).day()
    let dateStyle =
      Calendar.current.isDate(first, equalTo: last, toGranularity: .year) ? style : style.year()
    let range =
      first == last
      ? "on \(first.formatted(dateStyle))"
      : "from \(first.formatted(dateStyle)) to \(last.formatted(dateStyle))"
    let entries = summary.count == 1 ? "entry" : "entries"
    let subject = summary.count == 1 ? "it" : "them"
    return "This iPhone has \(summary.count) \(entries) \(range). Add \(subject) to the shared log?"
  }

  private static func conflictMessage(_ count: Int) -> String {
    switch count {
    case 0: "No conflicts."
    case 1: "1 conflict. This iPhone kept the entry it already had."
    default: "\(count) conflicts. This iPhone kept the entries it already had."
    }
  }
}
