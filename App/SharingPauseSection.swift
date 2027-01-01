import Core
import SwiftUI

/// Sharing that can't go on by itself: the key is gone, or the log needs a newer version.
struct SharingPauseSection: View {
  let flow: CaregiverFlow
  let scan: () -> Void
  @Environment(PracticeLiveSync.self) private var live

  var body: some View {
    if flow.liveMembership != nil {
      switch live.diagnostics(for: flow)?.lastErrorCode {
      case SyncFailure.keyMissing.rawValue:
        SettingsTray(title: "Key") {
          SettingsRow(title: "\(CaregiverFlow.lostKeyMessage)", symbol: "key") {}
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("caregiverKeyLost")
          settingsButton("Scan a code", symbol: "qrcode.viewfinder", action: scan)
            .accessibilityIdentifier("caregiverScanKey")
        }
      case SyncFailure.needsUpdate.rawValue:
        SettingsTray(title: "Update") {
          SettingsRow(title: "\(CaregiverFlow.updateMessage)", symbol: "arrow.down.app") {}
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("caregiverNeedsUpdate")
        }
      default: EmptyView()
      }
    }
  }
}

/// Says once what became of a log from an older version.
struct SharingSwitchAlert: ViewModifier {
  let flow: CaregiverFlow?

  func body(content: Content) -> some View {
    content.alert(
      "Share your log again",
      isPresented: Binding(
        get: { flow?.sharingSwitch == .cleaned }, set: { if !$0 { flow?.acknowledgeSwitch() } })
    ) {
      Button("OK") { flow?.acknowledgeSwitch() }
    } message: {
      Text(CaregiverFlow.switchMessage)
    }
  }
}
