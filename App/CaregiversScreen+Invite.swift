import SwiftUI

struct CaregiverOwnerInvite: View {
  let flow: CaregiverFlow
  @Environment(\.scenePhase) private var scenePhase
  @State private var showingDisclosure = false
  @State private var lastExpiry: Date?

  var body: some View {
    SettingsTray(title: "Shared log") {
      SettingsRow(title: "You own this log.", symbol: "person.crop.circle") {}
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("caregiverOwner")
      if flow.invite == nil && !showingDisclosure {
        settingsButton("Invite partner", symbol: "qrcode") { showingDisclosure = true }
          .accessibilityIdentifier("caregiverInvite")
      }
    }
    if let invite = flow.invite {
      CaregiverInviteCode(invite: invite, renew: showCode)
        .task(id: scenePhase == .active ? invite.expiresAt : nil) {
          guard scenePhase == .active else { return }
          let resuming = lastExpiry == invite.expiresAt
          lastExpiry = invite.expiresAt
          await flow.watchInvite(invite, resuming: resuming)
        }
        .onAppear { showingDisclosure = false }
    } else if showingDisclosure {
      SettingsTray(title: "Invite partner") {
        SettingsRow(
          title: "Anyone who scans and signs in with Apple can read this log immediately.",
          symbol: "person.2"
        ) {}
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("caregiverDisclosure")
        settingsButton("Show code", symbol: "qrcode", action: showCode)
          .accessibilityIdentifier("caregiverShowCode")
        settingsButton("Cancel", symbol: "xmark") { showingDisclosure = false }
      }
    }
  }

  private func showCode() {
    Task { await flow.makeInvite() }
  }
}
