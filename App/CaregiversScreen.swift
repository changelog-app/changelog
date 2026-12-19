import Core
import SwiftUI

struct CaregiversScreen: View {
  let flow: CaregiverFlow
  @State private var scanner = false
  @State private var name = "Caregiver"
  @State private var confirmation: ExitConfirmation?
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
    SettingsPage(title: "Caregivers") {
      if !SyncPolicy.realDataEnabled {
        Label("Practice journal", systemImage: "book.closed")
          .font(.headline)
        Text("Only practice entries are used here. Your own journal stays on this iPhone.")
      }
      switch flow.account.state {
      case .notConfigured:
        Text("Sync isn't set up in this build.")
      case .recoveryUnavailable, .deletionRecovery:
        Text("Open Account to finish your account request before sharing.")
      case .signedOut, .signedIn:
        if flow.accountChanged {
          ProgressView("Checking account")
        } else if flow.available {
          content.disabled(flow.busy)
        } else {
          Text("Sharing isn't available for this journal.")
        }
      }
      if let membership = flow.liveMembership {
        syncStatusLink.id(membership.join)
      }
      if flow.busy { ProgressView("Please wait") }
      if let message = flow.message {
        Text(message).accessibilityIdentifier("caregiverError")
        if message == "Couldn't sync. Tap to retry." {
          action("Retry", id: "caregiverRetryMembership") { await flow.checkMembership() }
        }
      }
      ErasePhoneButton().disabled(flow.busy)
    }
    .buttonStyle(.bordered)
    .controlSize(.large)
    .navigationBarBackButtonHidden(flow.busy)
    .refreshable { await flow.refresh() }
    .onDisappear { QATraceHook("caregivers disappear") }
    .onChange(of: flow.busy) { _, new in QATraceHook("caregivers busy \(new)") }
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
    .alert(
      confirmation?.title ?? "",
      isPresented: Binding(
        get: { confirmation != nil }, set: { QATraceHook("alert set \($0)"); if !$0 { confirmation = nil } }),
      presenting: confirmation
    ) { item in
      Button(item.button, role: .destructive) {
        Task { await flow.confirm(item.action, enrollment: item.enrollment) }
      }
      Button("Cancel", role: .cancel) { QATraceHook("alert cancel") }
    } message: { item in
      Text(item.message)
    }
    .onChange(of: flow.message) {
      if let message = flow.message { AccessibilityNotification.Announcement(message).post() }
    }
    .sheet(isPresented: $scanner) {
      CaregiverScanner { value in
        name = "Partner"
        flow.scan(value)
      }
    }
  }

}

extension CaregiversScreen {
  @ViewBuilder private var content: some View {
    switch flow.page {
    case .opening:
      if !flow.busy { refreshButton }
    case .home:
      Button(
        SyncPolicy.realDataEnabled ? "Create a shared log" : "Try sharing with practice entries"
      ) {
        name = "Caregiver"
        flow.startCreate()
      }
      .accessibilityIdentifier("caregiverCreate")
      Button("Join a partner’s log") { scanner = true }
        .accessibilityIdentifier("caregiverJoin")
    case .ended:
      heading("Sharing ended. Entries stay on this iPhone.", id: "caregiverSharingEnded")
      Button("Start a new shared log") {
        name = "Caregiver"
        flow.startCreate()
      }
      .accessibilityIdentifier("caregiverRestart")
      Button("Join a partner’s log") { scanner = true }
        .accessibilityIdentifier("caregiverJoin")
    case .create: profile(joining: false)
    case .join: profile(joining: true)
    case .owner:
      owner
    case .waiting:
      heading("Waiting for approval", id: "caregiverWaiting")
      Text(
        "Ask your partner to open Caregivers and approve your request. Your entries haven’t been shared."
      )
      refreshButton
    case .choice(let summary):
      heading(Self.prompt(summary), id: "caregiverSummary")
      Text(
        "Add includes these entries in the shared log. If entries with the same ID differ, this iPhone keeps its copy."
      )
      Text(
        "Archive keeps a copy on this iPhone for export and hides the entries from the shared timeline."
      )
      action("Add", id: "caregiverAdd") { await flow.choose(.add) }
      action("Archive", id: "caregiverArchive") { await flow.choose(.archive) }
      exitButton(.leave)
    case .resuming(let choice):
      Text(choice == .add ? "Finish adding your entries." : "Finish archiving your entries.")
        .accessibilityIdentifier("caregiverResumeChoice")
      action("Continue", id: "caregiverResume") { await flow.choose(choice) }
      exitButton(.leave)
    case .joined(let count, let conflicts):
      heading("You’ve joined the log.", id: "caregiverJoined")
      Text(
        count == 1
          ? "1 entry in this log on your iPhone." : "\(count) entries in this log on your iPhone."
      )
      .accessibilityIdentifier("caregiverPracticeCount")
      if let conflicts {
        Text(Self.conflictMessage(conflicts))
          .accessibilityIdentifier("caregiverConflicts")
      }
      refreshButton
      exitButton(.leave)
    }
  }

  private var syncStatusLink: some View {
    NavigationLink {
      #if DEBUG && targetEnvironment(simulator)
        if let journal = outageFixture {
          CaregiverSyncStatusFixture(journal: journal)
        } else {
          CaregiverLiveStatus(sharingEnded: flow.sharingEnded)
        }
      #else
        CaregiverLiveStatus(sharingEnded: flow.sharingEnded)
      #endif
    } label: {
      Label("Sync status", systemImage: "icloud")
        .frame(minHeight: Pebble.Size.minTapTarget)
    }
    .accessibilityIdentifier("caregiverSyncStatus")
  }

  #if DEBUG && targetEnvironment(simulator)
    private var outageFixture: Journal? {
      guard QAHooks.enabled, UserDefaults.standard.bool(forKey: "qaSyncOutage"),
        let member = flow.liveMembership
      else { return nil }
      return try? flow.practiceJournal(for: member)
    }
  #endif

  @ViewBuilder private func profile(joining: Bool) -> some View {
    if flow.account.state != .signedIn {
      Text(joining ? "Sign in to ask to join your partner’s log." : "Sign in to create your log.")
      AppleSignInControl(style: mode == .light ? .black : .white) {
        Task { await flow.signIn() }
      }
      .id(mode == .light)
      .frame(height: max(signInHeight, Pebble.Size.minTapTarget))
    } else {
      Text("What should your partner call you?")
        .font(.headline)
      TextField("Display name", text: $name)
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel("Display name")
        .accessibilityIdentifier("caregiverName")
        .focused($editingName)
        .submitLabel(.done)
        .onSubmit { editingName = false }
      Text("Use 1 to 40 characters. A nickname is fine.")
      action(joining ? "Ask to join" : "Create log", id: "caregiverSubmit") {
        editingName = false
        await flow.submit(name: name)
      }
      .disabled(
        !(1...40).contains(
          name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count))
    }
    Button("Cancel") { flow.cancelProfile() }
  }

  @ViewBuilder private var owner: some View {
    heading("You own this log.", id: "caregiverOwner")
    if let invite = flow.invite {
      CaregiverInviteCode(invite: invite) { Task { await flow.makeInvite() } }
    } else {
      action("Invite partner", id: "caregiverInvite") { await flow.makeInvite() }
    }
    ForEach(flow.requests) { member in
      heading("\(member.displayName) wants to join", id: "caregiverRequest")
      Text("Check that this is your partner before you approve.")
      action("Approve", id: "caregiverApprove") { await flow.decide(member, approve: true) }
        .accessibilityLabel("Approve \(member.displayName)")
      action("Decline", id: "caregiverDecline") { await flow.decide(member, approve: false) }
        .accessibilityLabel("Decline \(member.displayName)")
    }
    ForEach(flow.members) { member in
      exitButton(.remove(member))
    }
    refreshButton
    exitButton(.delete)
  }

  private func exitButton(_ action: CaregiverFlow.Exit) -> some View {
    let item = flow.enrollment.map { ExitConfirmation(action: action, enrollment: $0) }
    return Button(item?.label ?? "", role: .destructive) { confirmation = item }
      .accessibilityIdentifier(item?.identifier ?? "")
  }

  private var refreshButton: some View {
    action("Refresh", id: "caregiverRefresh") { await flow.refresh() }
  }

  private struct ExitConfirmation {
    let action: CaregiverFlow.Exit
    let enrollment: UUID

    var label: String {
      switch action {
      case .leave: "Leave the shared log"
      case .remove(let member): "Remove \(member.displayName)"
      case .delete: "Delete the shared log"
      }
    }

    var title: String { "\(label)?" }

    var button: String {
      switch action {
      case .leave: "Leave"
      case .remove: "Remove"
      case .delete: "Delete"
      }
    }

    var identifier: String { "caregiver\(button)" }

    var message: String {
      switch action {
      case .leave:
        "Every iPhone signed in as you stops syncing. Entries already on those iPhones stay there. "
          + "Your partner keeps the shared log."
      case .remove(let member):
        "Every iPhone signed in as \(member.displayName) stops syncing. "
          + "Entries already on \(member.displayName)’s iPhones stay there. You keep the shared log."
      case .delete:
        "It’s deleted from the sync server. Each iPhone keeps all entries it already has, "
          + "including ones your partner logged."
      }
    }
  }

  private func heading(_ title: String, id: String) -> some View {
    Text(title).font(.headline).accessibilityAddTraits(.isHeader).accessibilityIdentifier(id)
  }

  private func action(
    _ title: String, id: String, perform: @escaping @MainActor () async -> Void
  ) -> some View {
    Button(title) { Task { await perform() } }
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
