import Core
import SwiftUI

extension SettingsView {
  @ViewBuilder func syncDestination(_ destination: SettingsSyncSetup.Destination) -> some View {
    if let flow = account.caregiverFlow {
      switch destination {
      case .account:
        AccountScreen(account: flow.account, busy: $accountBusy) { succeeded in
          await syncSetup.finishSignIn(succeeded, flow: flow)
        }
      case .caregivers:
        CaregiversScreen(flow: flow)
      }
    }
  }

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

      if let flow = account.caregiverFlow { syncSwitch(flow) }
    }
  }

  private func syncSwitch(_ flow: CaregiverFlow) -> some View {
    let real = SyncPolicy.realDataEnabled
    let title: LocalizedStringKey = real ? "Sync with caregivers" : "Sync practice entries"
    let enabled = real ? store.syncEnabled : flow.liveMembership != nil
    let subtitle =
      real ? (enabled ? "Turning off ends sharing" : "This iPhone only") : "Today stays private"
    let canStart = flow.account.state == .signedOut || flow.account.state == .signedIn
    let binding = Binding(
      get: { enabled },
      set: { requested in
        guard requested, !enabled, !accountBusy else { return }
        accountBusy = true
        Task {
          await syncSetup.start(flow)
          accountBusy = false
        }
      })
    return Toggle(isOn: binding) {
      SettingsRow(
        title: title, symbol: "arrow.triangle.2.circlepath", subtitle: subtitle, stackTrailing: true
      ) {
        PebbleSwitchTrack(isOn: enabled)
      }
    }
    .toggleStyle(PebbleSwitchStyle(label: title))
    .disabled(enabled || !canStart || !flow.available || flow.busy)
    .accessibilityHint(subtitle)
    .accessibilityIdentifier("settingsSyncSwitch")
  }
}
