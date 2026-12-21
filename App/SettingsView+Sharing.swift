import Core
import SwiftUI

extension SettingsView {
  var accountStatus: String { account.service?.state.statusText ?? "Checking" }

  var sharingStatus: SharingStatus {
    account.caregiverFlow?.displayStatus(live: live)
      ?? SharingStatus(phase: .opening, roster: nil, diagnostics: nil)
  }

  var accountAndSharing: some View {
    let status = sharingStatus
    return SettingsTray(title: "Account and sharing") {
      settingsLink("Account", subtitle: accountStatus, symbol: "person.crop.circle") {
        if let service = account.service {
          AccountScreen(account: service, busy: $accountBusy)
        }
      }
      .disabled(account.service == nil)
      .accessibilityHint("Opens account settings")
      .accessibilityIdentifier("settingsAccount")

      settingsLink("Caregivers", subtitle: status.value, symbol: "person.2") {
        if let flow = account.caregiverFlow {
          CaregiversScreen(flow: flow)
        }
      }
      .disabled(account.caregiverFlow == nil)
      .accessibilityValue(status.spokenValue)
      .modifier(SharingAnnouncement(status: status))
      .accessibilityIdentifier("settingsCaregivers")
    }
  }
}
