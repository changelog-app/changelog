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
    case .owner: return ExitConfirmation(action: .end, enrollment: enrollment)
    case .joined: return ExitConfirmation(action: .leave, enrollment: enrollment)
    case .choice:
      return flow.isOwner ? nil : ExitConfirmation(action: .leave, enrollment: enrollment)
    default: return nil
    }
  }

  @ViewBuilder var exitTray: some View {
    if let exit {
      SettingsTray(title: "Membership") {
        let symbol =
          flow.isOwner ? "person.2.slash" : "rectangle.portrait.and.arrow.right"
        settingsButton(exit.label, symbol: symbol, destructive: true) { confirmation = exit }
          .accessibilityIdentifier(exit.identifier)
          .accessibilityHint(flow.isOwner ? "Asks before ending sharing" : "Asks before leaving")
      }
    }
  }

  struct ExitConfirmation {
    let action: CaregiverFlow.Exit
    let enrollment: CaregiverFlow.Enrollment

    var label: String {
      switch action {
      case .leave: "Leave the shared log"
      case .remove(let member): "Remove \(member.displayName)"
      case .end: "End sharing for everyone"
      }
    }

    var title: String { "\(label)?" }

    var button: String {
      switch action {
      case .leave: "Leave"
      case .remove: "Remove"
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
        "Every iPhone stops syncing and keeps its entries. "
          + "The copy on the server is deleted and can’t be brought back. "
          + "Entries another iPhone hasn’t sent yet stay on that iPhone."
      }
    }
  }
}
