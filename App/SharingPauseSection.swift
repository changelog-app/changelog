import Core
import SwiftUI

/// Sharing that can't go on by itself: the key is gone, or the log needs a newer version.
struct SharingPauseSection: View {
  let flow: CaregiverFlow
  let scan: (KeyWait) -> Void
  let startNew: (KeyWait) -> Void
  @Environment(PracticeLiveSync.self) private var live

  var body: some View {
    if flow.liveMembership != nil {
      switch live.diagnostics(for: flow)?.lastErrorCode {
      case SyncFailure.keyMissing.rawValue:
        SettingsTray(title: "Key") {
          SettingsRow(title: "\(CaregiverFlow.lostKeyMessage)", symbol: "key") {}
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("caregiverKeyLost")
          if let log = flow.sharingKeyWait {
            KeyNoticeRow(flow: flow, log: log)
            settingsButton("Scan a code", symbol: "qrcode.viewfinder") { scan(log) }
              .accessibilityIdentifier("caregiverScanKey")
            KeyHints(flow: flow, log: log)
            settingsButton("\(SharingTexts.giveUp)", symbol: "person.2.badge.plus") {
              startNew(log)
            }
            .accessibilityIdentifier("caregiverStartNew")
          }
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

extension CaregiverFlow {
  /// Syncing stopped because the log's key is gone from this phone.
  func lostKey(_ live: PracticeLiveSync) -> Bool {
    liveMembership != nil
      && live.diagnostics(for: self)?.lastErrorCode == SyncFailure.keyMissing.rawValue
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
