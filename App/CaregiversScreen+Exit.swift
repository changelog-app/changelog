import Core
import SwiftUI

extension CaregiversScreen {
  @ViewBuilder func memberRow(_ entry: RosterEntry) -> some View {
    let several = flow.logReturn.severalDevices.contains(entry.id)
    let role =
      (entry.role == .owner ? "Owner" : "Partner") + (several ? " · on more than one device" : "")
    let name = entry.isSelf ? "\(entry.displayName) (You)" : entry.displayName
    let stacked = typeSize.isAccessibilitySize
    let layout =
      stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
      : AnyLayout(HStackLayout(spacing: 0))
    layout {
      SettingsRow(title: "\(name)", symbol: "person", subtitle: role) {}
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(role)")
        .accessibilityIdentifier(entry.isSelf ? "caregiverMemberSelf" : "caregiverMemberPeer")
      if flow.isOwner, let member = entry.removalTarget, let enrollment = flow.enrollment {
        let item = ExitConfirmation(action: .remove(member), enrollment: enrollment)
        Button(role: .destructive) {
          confirmation = item
        } label: {
          Text("Remove")
            .foregroundStyle(palette.destructiveText)
            .frame(minHeight: Pebble.Size.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.label)
        .accessibilityHint("Asks before removing")
        .accessibilityIdentifier(item.identifier)
        .padding(.leading, stacked ? Size.rowPadding.leading : 0)
        .padding(.bottom, stacked ? Size.rowPadding.bottom : 0)
        .padding(.trailing, Size.rowPadding.trailing)
      }
    }
  }

  private var exit: ExitConfirmation? {
    guard flow.account.state == .signedIn, flow.available, !flow.accountChanged,
      let enrollment = flow.enrollment
    else { return nil }
    switch flow.page {
    case .owner: return ExitConfirmation(action: .delete, enrollment: enrollment)
    case .joined: return ExitConfirmation(action: .leave, enrollment: enrollment)
    case .choice, .resuming:
      return flow.isOwner ? nil : ExitConfirmation(action: .leave, enrollment: enrollment)
    default: return nil
    }
  }

  @ViewBuilder var exitTray: some View {
    if let exit, case .leave = exit.action {
      SettingsTray(title: "Membership") {
        let symbol = "rectangle.portrait.and.arrow.right"
        settingsButton(exit.label, symbol: symbol, destructive: true) { confirmation = exit }
          .accessibilityIdentifier(exit.identifier)
          .accessibilityHint("Asks before leaving")
      }
    }
    if let user = flow.currentUser, !flow.accountChanged, canManageSharing {
      ManageSharingTray(flow: flow, user: user, exit: exit, confirmation: $confirmation)
        .id(user)
    }
  }

  private var canManageSharing: Bool {
    switch flow.page {
    case .home, .ended, .owner, .joined: flow.logReturn.phase == nil
    default: false
    }
  }

  struct ExitConfirmation {
    let action: CaregiverFlow.Exit
    let enrollment: CaregiverFlow.Enrollment

    var label: String {
      switch action {
      case .leave: "Leave the shared log"
      case .remove(let member): "Remove \(member.displayName)"
      case .delete: "Delete the shared log"
      case .end: "End sharing for everyone"
      }
    }

    var title: String { "\(label)?" }

    var button: String {
      switch action {
      case .leave: "Leave"
      case .remove: "Remove"
      case .delete: "Delete"
      case .end: "End sharing"
      }
    }

    var identifier: String { "caregiver\(button)" }

    var message: String {
      switch action {
      case .leave:
        "Every iPhone signed in as you stops syncing. Entries already on those iPhones stay there. "
          + "Your partner keeps the shared log. Unsent entries won’t sync."
      case .remove(let member):
        "Every iPhone signed in as \(member.displayName) stops syncing. "
          + "Entries already on \(member.displayName)’s iPhones stay there. You keep the shared log."
          + " Unsent entries on their iPhones won’t sync."
      case .end:
        "Every iPhone stops syncing. Unsent entries won’t sync. Each iPhone keeps its entries. "
          + "The log stays on the server until you delete it or your account."
      case .delete:
        "It’s deleted from the sync server. Each iPhone keeps all entries it already has, "
          + "including ones your partner logged."
      }
    }
  }
}

private struct ManageSharingTray: View {
  let flow: CaregiverFlow
  let user: UUID
  let exit: CaregiversScreen.ExitConfirmation?
  @Binding var confirmation: CaregiversScreen.ExitConfirmation?
  @State private var logs: [LeftoverLog] = []
  @State private var selected: LeftoverLog?
  @State private var failed = false

  var body: some View {
    VStack(spacing: 0) {
      if canDeleteActive || !logs.isEmpty || failed {
        SettingsTray(title: "Manage sharing") {
          if let exit, canDeleteActive {
            settingsButton(exit.label, symbol: "trash", destructive: true) { confirmation = exit }
              .accessibilityIdentifier(exit.identifier)
              .accessibilityHint("Asks before deleting")
          }
          ForEach(logs) { log in
            settingsButton(
              log.title, symbol: "trash", subtitle: subtitle(log), destructive: true
            ) { selected = log }
            .accessibilityHint("Asks before deleting")
            .accessibilityIdentifier(
              log.practice ? "caregiverDeletePractice" : "caregiverDeleteEnded")
          }
          if failed {
            settingsButton(
              "Retry", symbol: "arrow.clockwise", subtitle: "Couldn’t check for ended logs."
            ) { Task { await load() } }
          }
        }
      }
    }
    .task(id: flow.busy) {
      guard !flow.busy else { return }
      await load()
    }
    .alert(
      "\(selected?.title ?? "")?",
      isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
      presenting: selected
    ) { log in
      Button("Delete", role: .destructive) {
        Task { await delete(log) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { log in
      Text(
        log.practice
          ? "This deletes the practice log from the server. Your own entries aren’t in it."
          : "\(subtitle(log)). This deletes the shared log from the server. "
            + "Each iPhone keeps its entries."
      )
    }
  }

  private var canDeleteActive: Bool {
    if case .delete = exit?.action { return true }
    return false
  }

  private func subtitle(_ log: LeftoverLog) -> String {
    log.endedAt.map { "Ended \($0.formatted(date: .abbreviated, time: .standard))" }
      ?? "Practice sharing isn’t in the app anymore."
  }

  private func load() async {
    failed = false
    do {
      let scope = try flow.scope()
      guard scope.user == user else { return }
      let result = try await scope.client.leftoverLogs()
      try flow.check(scope)
      logs = result
    } catch {
      guard !Task.isCancelled else { return }
      logs = []
      failed = true
    }
  }

  private func delete(_ log: LeftoverLog) async {
    guard flow.currentUser == user, logs.contains(log) else { return }
    await flow.run("Couldn’t confirm deletion. Refresh to check the ended log.") {
      let scope = try flow.scope()
      guard scope.user == user else { throw MembershipError.forbidden }
      try await scope.client.deleteLeftoverLog(logID: log.id)
      try flow.check(scope)
      logs.removeAll { $0.id == log.id }
    }
  }
}

extension LeftoverLog {
  fileprivate var title: String { practice ? "Delete practice log" : "Delete ended log" }
}
