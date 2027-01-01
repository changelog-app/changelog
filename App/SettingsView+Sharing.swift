import Core
import SwiftUI

extension SettingsView {
  @ViewBuilder func syncDestination(_ destination: SettingsSyncSetup.Destination) -> some View {
    if let flow = account.caregiverFlow {
      switch destination {
      case .account:
        AccountScreen(
          account: flow.account, busy: $accountBusy, flow: flow, openCaregivers: openCaregivers
        ) { succeeded in
          await syncSetup.finishSignIn(succeeded, flow: flow)
        }
      case .caregivers:
        CaregiversScreen(flow: flow, store: store)
      }
    }
  }

  private func openCaregivers() { syncSetup.destination = .caregivers }

  var accountStatus: String { account.service?.state.statusText ?? "Checking" }

  var sharingStatus: SharingStatus {
    account.caregiverFlow?.displayStatus(live: live)
      ?? SharingStatus(phase: .opening, roster: nil, diagnostics: nil)
  }

  var accountAndSharing: some View {
    VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.footnoteGap) {
      accountTray
      if let failure = syncSetup.failure, let flow = account.caregiverFlow {
        SettingsFootnote {
          HStack {
            Text(failure)
            Button("Retry") { changeSync(false, flow: flow) }
              .frame(minWidth: Pebble.Size.minTapTarget, minHeight: Pebble.Size.minTapTarget)
              .disabled(flow.busy)
          }
        }
      }
    }
  }

  private var accountTray: some View {
    let status = sharingStatus
    let notice = store.newerEntriesMessage
    let subtitle = [status.settingsSubtitle, notice].compactMap { $0 }.joined(separator: "\n")
    let spoken = [status.spokenValue, notice].compactMap { $0 }.joined(separator: "\n")
    return SettingsTray(title: "Account and sharing") {
      settingsLink("Account", subtitle: accountStatus, symbol: "person.crop.circle") {
        if let service = account.service {
          AccountScreen(
            account: service, busy: $accountBusy, flow: account.caregiverFlow,
            openCaregivers: openCaregivers)
        }
      }
      .disabled(account.service == nil)
      .accessibilityHint("Opens account settings")
      .accessibilityIdentifier("settingsAccount")

      settingsLink("Caregivers", subtitle: subtitle, symbol: "person.2") {
        if let flow = account.caregiverFlow {
          CaregiversScreen(flow: flow, store: store)
        }
      }
      .disabled(account.caregiverFlow == nil)
      .accessibilityValue(spoken)
      .modifier(NewerEntriesAnnouncement(store: store))
      .modifier(
        SharingAnnouncement(
          status: status, failure: syncSetup.failure,
          busy: accountBusy || account.service?.isErasing == true)
      )
      .accessibilityIdentifier("settingsCaregivers")

      if let flow = account.caregiverFlow {
        if let retry = status.retry {
          SharingStatusRow.SharingRetryButton(flow: flow, retry: retry)
        }
        syncSwitch(flow)
      }
    }
  }

  private func syncSwitch(_ flow: CaregiverFlow) -> some View {
    let title: LocalizedStringKey = "Sync with caregivers"
    let enabled = flow.liveMembership != nil
    let subtitle = syncHint(flow)
    let canStart = flow.account.state == .signedOut || flow.account.state == .signedIn
    let confirmation = syncSetup.pending.map {
      CaregiversScreen.ExitConfirmation(
        action: $0.owner ? .end : .leave, enrollment: $0.member.enrollment)
    }
    let binding = Binding(
      get: { enabled },
      set: { requested in
        guard requested != enabled else { return }
        changeSync(requested, flow: flow)
      })
    return Toggle(isOn: binding) {
      SettingsRow(
        title: title, symbol: "arrow.triangle.2.circlepath", subtitle: subtitle, stackTrailing: true
      ) {
        PebbleSwitchTrack(isOn: enabled)
      }
    }
    .toggleStyle(PebbleSwitchStyle(label: title))
    .disabled(!canStart || !flow.available || flow.busy)
    .accessibilityHint(subtitle)
    .accessibilityIdentifier("settingsSyncSwitch")
    .onChange(of: flow.liveMembership) { syncSetup.resetExit() }
    .alert(
      confirmation?.title ?? "", isPresented: presentingOff(owner: false),
      presenting: syncSetup.pending
    ) { item in
      Button("Leave", role: .destructive) { confirmOff(item, flow: flow) }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text(confirmation?.message ?? "")
    }
    .sheet(isPresented: presentingOff(owner: true)) {
      if let item = syncSetup.pending, let confirmation {
        EndSharingSheet(item: confirmation) { confirmOff(item, flow: flow) }
      }
    }
  }

  private func syncHint(_ flow: CaregiverFlow) -> String {
    switch flow.sharingPhase {
    case .opening, .checkFailed: "Checking sharing…"
    case .redeemedUnresolved: "Finish setup in Caregivers"
    case .notEnrolled, .ended: "This iPhone only"
    case .active:
      flow.isOwner ? "Turning off ends sharing for everyone" : "Turn off to leave the log"
    }
  }

  private func presentingOff(owner: Bool) -> Binding<Bool> {
    Binding(
      get: { syncSetup.pending?.owner == owner },
      set: { if !$0, syncSetup.pending?.owner == owner { syncSetup.pending = nil } })
  }

  private func changeSync(_ requested: Bool, flow: CaregiverFlow) {
    guard !accountBusy, !flow.busy else { return }
    accountBusy = true
    Task {
      if requested {
        await syncSetup.start(flow)
      } else {
        await syncSetup.requestOff(flow)
      }
      accountBusy = false
    }
  }

  private func confirmOff(_ item: SettingsSyncSetup.Off, flow: CaregiverFlow) {
    guard !accountBusy else { return }
    accountBusy = true
    Task {
      await syncSetup.confirmOff(item, flow: flow)
      accountBusy = false
    }
  }
}

private struct EndSharingSheet: View {
  let item: CaregiversScreen.ExitConfirmation
  let confirm: () -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.pebblePalette) private var palette
  @State private var height: CGFloat = 0

  var body: some View {
    ScrollView {
      VStack(spacing: Pebble.Spacing.screenMargin) {
        Text(item.title)
          .font(.title2.bold())
          .multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader)
        SettingsTray(title: "Shared log") {
          fact("Every iPhone stops syncing and keeps its entries.", "person.2")
          fact("The copy on the server is deleted and can’t be brought back.", "trash")
          fact("Entries another iPhone hasn’t sent yet stay on that iPhone.", "iphone")
        }
        Button(item.button, role: .destructive, action: confirm)
          .buttonStyle(PebbleDestructiveButtonStyle())
          .accessibilityIdentifier("confirmEndSharing")
        Button("Cancel", role: .cancel) { dismiss() }
          .font(Pebble.TypeStyle.rowTitle)
          .frame(minHeight: Pebble.Size.minTapTarget)
      }
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.top, Pebble.Size.minTapTarget)
      .foregroundStyle(palette.textPrimary)
      .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { height = $0 })
    }
    .presentationDetents(height > 0 ? [.height(height)] : [.large])
    .presentationDragIndicator(.visible)
    .presentationBackground(palette.sheetBackground)
  }

  private func fact(_ text: LocalizedStringKey, _ symbol: String) -> some View {
    SettingsRow(title: text, symbol: symbol) {}.accessibilityElement(children: .combine)
  }
}
