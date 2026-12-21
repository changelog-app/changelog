import SwiftUI

extension CaregiversScreen {
  @ViewBuilder func memberRow(_ entry: RosterEntry) -> some View {
    let role = entry.role == .owner ? "Owner" : "Partner"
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

  var dataTray: some View {
    ErasePhoneControl { erase, busy, result in
      if exit != nil || erase != nil {
        VStack(alignment: .leading, spacing: Size.footnoteGap) {
          SettingsTray(title: "Data") {
            if let exit {
              let deleting = if case .delete = exit.action { true } else { false }
              let symbol = deleting ? "trash" : "rectangle.portrait.and.arrow.right"
              settingsButton(exit.label, symbol: symbol, destructive: true) { confirmation = exit }
                .accessibilityIdentifier(exit.identifier)
                .accessibilityHint(deleting ? "Asks before deleting" : "Asks before leaving")
            }
            if let erase {
              settingsButton("Erase this iPhone", symbol: "trash", destructive: true, action: erase)
                .disabled(busy)
                .accessibilityIdentifier("erase-phone")
                .accessibilityHint("Asks before erasing")
            }
          }
          if busy || result != nil {
            SettingsFootnote { ErasePhoneStatus(busy: busy, result: result) }
          }
        }
      }
    }
  }

  struct ExitConfirmation {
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
}
